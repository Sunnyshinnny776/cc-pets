#import "CCPetsTerminalFocus.h"
#import "CCPetsEvents.h"
#import "CCPetsPaths.h"
#import "CCPetsProcessIdentity.h"
#import "CCPetsIDEIntegration.h"
#import "CCPetsVSCodeIntegration.h"
#import "CCPetsRexIntegration.h"
#import <fcntl.h>
#import <limits.h>
#import <float.h>
#import <sys/file.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <stdlib.h>
#import <unistd.h>
#import <sqlite3.h>

static BOOL ProcessInfoForPID(pid_t pid, struct kinfo_proc *info) {
    if (pid <= 0) return NO;
    size_t length = sizeof(*info);
    int name[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    return sysctl(name, 4, info, &length, NULL, 0) == 0 && length > 0;
}

BOOL IsCodexDesktopFocusTarget(NSDictionary *target) {
    if (![target isKindOfClass:NSDictionary.class]) return NO;
    return [target[@"bundleID"] isEqual:@"com.openai.codex"] &&
        (![target[@"tty"] isKindOfClass:NSString.class] || [target[@"tty"] length] == 0);
}

BOOL CodexDesktopFocusTargetIsLive(NSDictionary *target, NSTimeInterval eventTime) {
    if (!IsCodexDesktopFocusTarget(target) || !(eventTime > 0)) return NO;
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.openai.codex"]) {
        if (!app.terminated && app.launchDate && app.launchDate.timeIntervalSince1970 <= eventTime) return YES;
    }
    return NO;
}

BOOL CodexDesktopApplicationIsRunning(void) {
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.openai.codex"]) {
        if (!app.terminated) return YES;
    }
    return NO;
}

NSString *const CCPetsAntigravityAppBundleIdentifier = @"com.google.antigravity";

BOOL IsAntigravityDesktopFocusTarget(NSDictionary *target) {
    if (![target isKindOfClass:NSDictionary.class]) return NO;
    return [target[@"bundleID"] isEqual:CCPetsAntigravityAppBundleIdentifier] &&
        (![target[@"tty"] isKindOfClass:NSString.class] || [target[@"tty"] length] == 0);
}

BOOL AntigravityDesktopApplicationIsRunning(void) {
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:CCPetsAntigravityAppBundleIdentifier]) {
        if (app.terminated || !app.bundleURL) continue;
        // The earlier VS Code-based Antigravity IDE can have the same bundle ID.
        NSString *backend = [app.bundleURL.path stringByAppendingPathComponent:@"Contents/Resources/bin/language_server"];
        if ([NSFileManager.defaultManager isExecutableFileAtPath:backend]) return YES;
    }
    return NO;
}

NSNumber *CodexPersistentThreadStatus(NSString *thread, NSString *codexHome) {
    if (thread.length == 0 || !codexHome.isAbsolutePath) return nil;
    sqlite3 *db = NULL;
    NSString *path = [codexHome stringByAppendingPathComponent:@"state_5.sqlite"];
    if (sqlite3_open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return nil;
    }
    sqlite3_busy_timeout(db, 10);
    sqlite3_stmt *statement = NULL;
    NSNumber *result = nil;
    // 索引不可读或版本改变时返回未知，不能把错误当作“会话已退出”。
    if (sqlite3_prepare_v2(db, "SELECT archived FROM threads WHERE id = ? LIMIT 1", -1, &statement, NULL) == SQLITE_OK) {
        sqlite3_bind_text(statement, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);
        int step = sqlite3_step(statement);
        if (step == SQLITE_ROW) result = @(sqlite3_column_int(statement, 0) == 0);
        else if (step == SQLITE_DONE) result = @NO;
    }
    sqlite3_finalize(statement);
    sqlite3_close(db);
    return result;
}

// 包装脚本没被走到时（用户直接跑 codex / claude，或终端窗口早于 shim 安装就已打开）
// 环境里没有 CC_PETS_TERMINAL_*。记录端自己是 Agent 的子进程，控制终端就是 Agent
// 所在的那个 tty，直接问内核即可——stdin 是 JSON 管道，isatty 这类办法在这里没用。
static NSString *ControllingTerminalName(void) {
    struct kinfo_proc info;
    if (!ProcessInfoForPID(getpid(), &info)) return @"";
    dev_t device = info.kp_eproc.e_tdev;
    if (device == NODEV) return @"";
    const char *tty = devname(device, S_IFCHR);
    return tty ? @(tty).lastPathComponent : @"";
}

// 承载终端的应用：沿父进程链往上走，第一个能被 NSRunningApplication 认领的就是
// GUI 应用本体（Ghostty / Terminal / iTerm2 …）。不能用"当前前台应用"兜底——
// Hook 触发时用户往往已经切到别的窗口，那样会把跳转目标记错。
static NSString *HostApplicationBundleIdentifier(void) {
    pid_t pid = getppid();
    for (NSUInteger depth = 0; depth < 16 && pid > 1; depth++) {
        NSString *bundleID = [NSRunningApplication
            runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
        if (bundleID.length > 0) return bundleID;
        struct kinfo_proc info;
        if (!ProcessInfoForPID(pid, &info)) break;
        pid = info.kp_eproc.e_ppid;
    }
    return @"";
}

// KERN_PROCARGS2 的布局：argc（int），可执行文件路径，若干 \0 填充，然后是 argc 个参数。
// 参数之后紧跟着环境变量；environment 非空时一并取出（系统自带程序的环境读不到，结果为空）。
static NSArray<NSString *> *ProcessArgumentsAndEnvironment(pid_t pid, NSMutableArray<NSString *> *environment) {
    int name[3] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t size = 0;
    if (sysctl(name, 3, NULL, &size, NULL, 0) != 0 || size <= sizeof(int)) return @[];
    NSMutableData *buffer = [NSMutableData dataWithLength:size];
    if (sysctl(name, 3, buffer.mutableBytes, &size, NULL, 0) != 0 || size <= sizeof(int)) return @[];
    const char *bytes = buffer.bytes;
    int argc = 0;
    memcpy(&argc, bytes, sizeof(argc));
    size_t offset = sizeof(argc);
    while (offset < size && bytes[offset] != '\0') offset++;  // 可执行文件路径
    while (offset < size && bytes[offset] == '\0') offset++;
    NSMutableArray<NSString *> *arguments = [NSMutableArray array];
    while (offset < size && (int)arguments.count < argc) {
        size_t length = strnlen(bytes + offset, size - offset);
        NSString *argument = [[NSString alloc] initWithBytes:bytes + offset length:length
            encoding:NSUTF8StringEncoding];
        [arguments addObject:argument ?: @""];
        offset += length + 1;
    }
    while (environment && offset < size && bytes[offset] != '\0') {
        size_t length = strnlen(bytes + offset, size - offset);
        NSString *entry = [[NSString alloc] initWithBytes:bytes + offset length:length encoding:NSUTF8StringEncoding];
        if (entry) [environment addObject:entry];
        offset += length + 1;
    }
    return arguments;
}

static NSArray<NSString *> *ProcessArguments(pid_t pid) {
    return ProcessArgumentsAndEnvironment(pid, nil);
}

// 升级前启动的会话没有记录分屏 ID，从仍在这个 TTY 上运行的进程环境里补。
NSDictionary *TerminalFocusTargetWithRexBlock(NSDictionary *target) {
    NSString *program = [target[@"program"] isKindOfClass:NSString.class] ? target[@"program"] : nil;
    NSString *tty = [target[@"tty"] isKindOfClass:NSString.class] ? [target[@"tty"] lastPathComponent] : nil;
    if (target[@"rexBlock"] || tty.length == 0 || ![program.lowercaseString isEqualToString:@"rex"]) return target;
    struct stat device;
    if (stat([@"/dev/" stringByAppendingString:tty].fileSystemRepresentation, &device) != 0) return target;
    int name[4] = { CTL_KERN, KERN_PROC, KERN_PROC_TTY, (int)device.st_rdev };
    size_t size = 0;
    if (sysctl(name, 4, NULL, &size, NULL, 0) != 0 || size == 0) return target;
    NSMutableData *buffer = [NSMutableData dataWithLength:size + 8 * sizeof(struct kinfo_proc)];
    size = buffer.length;
    if (sysctl(name, 4, buffer.mutableBytes, &size, NULL, 0) != 0) return target;
    const struct kinfo_proc *processes = buffer.bytes;
    for (size_t index = 0; index < size / sizeof(struct kinfo_proc); index++) {
        NSMutableArray<NSString *> *entries = [NSMutableArray array];
        ProcessArgumentsAndEnvironment(processes[index].kp_proc.p_pid, entries);
        NSMutableDictionary<NSString *, NSString *> *environment = [NSMutableDictionary dictionary];
        for (NSString *entry in entries) {
            for (NSString *key in @[@"TERM_PROGRAM", @"REX_BLOCK"]) {
                NSString *prefix = [key stringByAppendingString:@"="];
                if ([entry hasPrefix:prefix]) environment[key] = [entry substringFromIndex:prefix.length];
            }
        }
        // 以进程自己的 TERM_PROGRAM 为准：TTY 编号可能已被别的终端复用。
        NSString *block = CCPetsRexBlockForProgram(nil, environment);
        if (!block) continue;
        NSMutableDictionary *resolved = [target mutableCopy];
        resolved[@"rexBlock"] = block;
        return resolved;
    }
    return target;
}

// 新版 Codex 把各个终端里的会话都交给一个常驻的共享服务（codex app-server --managed-daemon）
// 执行，hook 是这个服务拉起的，继承的是它自己的环境。那份环境停在第一次拉起服务的终端上：
// 实测服务从 IntelliJ 启动后，VS Code 里的 Codex 会话事件全被记成 IntelliJ 的 ttys001，
// 点气泡跳到了别的终端。此时 CC_PETS_TERMINAL_*、控制终端、父进程链都说明不了会话在哪儿。
BOOL TerminalFocusRunsUnderSharedAgentHost(void) {
    pid_t pid = getppid();
    for (NSUInteger depth = 0; depth < 16 && pid > 1; depth++) {
        if ([ProcessArguments(pid) containsObject:@"--managed-daemon"]) return YES;
        struct kinfo_proc info;
        if (!ProcessInfoForPID(pid, &info)) break;
        pid = info.kp_eproc.e_ppid;
    }
    return NO;
}

static NSString *TerminalTargetValue(NSDictionary<NSString *, NSString *> *environment,
    NSString *key, NSUInteger maximumLength) {
    return SanitizedShortString(environment[key], maximumLength);
}

NSDictionary *TerminalFocusTargetFromEnvironment(void) {
    // 记不准就不记：没有目标时点气泡不跳，比跳到别人的终端好。
    if (TerminalFocusRunsUnderSharedAgentHost()) return @{};
    NSDictionary<NSString *, NSString *> *environment = NSProcessInfo.processInfo.environment;
    NSString *tty = environment[@"CC_PETS_TERMINAL_TTY"];
    if ([tty isKindOfClass:NSString.class]) tty = tty.lastPathComponent;
    tty = SanitizedShortString(tty, 64);
    NSString *program = TerminalTargetValue(environment, @"CC_PETS_TERMINAL_PROGRAM", 64);
    NSString *session = TerminalTargetValue(environment, @"CC_PETS_TERMINAL_SESSION", 128);
    NSString *bundleID = TerminalTargetValue(environment, @"CC_PETS_TERMINAL_BUNDLE_ID", 128);
    NSString *ideInstance = TerminalTargetValue(environment, @"CC_PETS_IDE_INSTANCE_ID", 64);
    NSString *ideTerminal = TerminalTargetValue(environment, @"CC_PETS_IDE_TERMINAL_ID", 64);
    NSString *titleToken = environment[@"CC_PETS_BRIDGE_TITLE_TOKEN"];
    if (tty.length == 0) tty = SanitizedShortString(ControllingTerminalName(), 64);
    if (bundleID.length == 0) {
        bundleID = SanitizedShortString(HostApplicationBundleIdentifier(), 128);
    }
    if (tty.length == 0 && program.length == 0 && session.length == 0 && bundleID.length == 0 && ideInstance.length == 0) {
        return @{};
    }
    NSMutableDictionary *target = [NSMutableDictionary dictionary];
    if (tty.length > 0) target[@"tty"] = tty;
    if (program.length > 0) target[@"program"] = program;
    if (session.length > 0) target[@"session"] = session;
    if (bundleID.length > 0) target[@"bundleID"] = bundleID;
    if (titleToken.length == 36 && [[NSUUID alloc] initWithUUIDString:titleToken]) target[@"bridgeTitleToken"] = titleToken;
    if (ideInstance.length > 0 && ideTerminal.length > 0) {
        target[@"ideInstance"] = ideInstance;
        target[@"ideTerminal"] = ideTerminal;
    }
    NSString *rexBlock = CCPetsRexBlockForProgram(program, environment);
    if (rexBlock) target[@"rexBlock"] = rexBlock;
    return target;
}

NSString *FrontmostApplicationBundleIdentifier(void) {
    return NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier ?: @"";
}

static BOOL RunTerminalSelectionScript(NSString *bundleID, NSString *ttyName) {
    if (ttyName.length == 0) return NO;
    NSString *tty = [@"/dev/" stringByAppendingString:ttyName.lastPathComponent];
    NSString *source = nil;
    if ([bundleID isEqualToString:@"com.apple.Terminal"]) {
        source = [NSString stringWithFormat:
            @"tell application \"Terminal\"\n"
             "repeat with terminalWindow in windows\n"
             "repeat with terminalTab in tabs of terminalWindow\n"
             "if (tty of terminalTab) is \"%@\" then\n"
             "set selected tab of terminalWindow to terminalTab\n"
             "set index of terminalWindow to 1\n"
             "activate\n"
             "return true\n"
             "end if\n"
             "end repeat\n"
             "end repeat\n"
             "end tell\n"
             "return false", tty];
    } else if ([bundleID isEqualToString:@"com.googlecode.iterm2"]) {
        source = [NSString stringWithFormat:
            @"tell application \"iTerm2\"\n"
             "repeat with terminalWindow in windows\n"
             "repeat with terminalTab in tabs of terminalWindow\n"
             "repeat with terminalSession in sessions of terminalTab\n"
             "if (tty of terminalSession) is \"%@\" then\n"
             "select terminalSession\n"
             "select terminalWindow\n"
             "activate\n"
             "return true\n"
             "end if\n"
             "end repeat\n"
             "end repeat\n"
             "end repeat\n"
             "end tell\n"
             "return false", tty];
    } else if ([bundleID isEqualToString:@"com.mitchellh.ghostty"]) {
        // Ghostty 1.4 起暴露 tty。先选中所属标签页并激活应用，再聚焦分屏；
        // 不只依赖 focus 内部异步的窗口前置，状态卡本身是 NonactivatingPanel。
        source = [NSString stringWithFormat:
            @"tell application \"Ghostty\"\n"
             "repeat with terminalWindow in windows\n"
             "repeat with terminalTab in tabs of terminalWindow\n"
             "repeat with terminalSurface in terminals of terminalTab\n"
             "if (tty of terminalSurface) is \"%@\" then\n"
             "set targetID to id of terminalSurface\n"
             "select tab terminalTab\n"
             "activate\n"
             "focus (terminal id targetID)\n"
             "return true\n"
             "end if\n"
             "end repeat\n"
             "end repeat\n"
             "end repeat\n"
             "end tell\n"
             "return false", tty];
    }
    if (!source) return NO;
    NSDictionary *error = nil;
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:source];
    NSAppleEventDescriptor *result = [script executeAndReturnError:&error];
    if (error) {
        NSLog(@"Terminal focus failed: bundle=%@ tty=%@ error=%@", bundleID, tty, error);
    } else {
        NSLog(@"Terminal focus: bundle=%@ tty=%@ matched=%@", bundleID, tty,
            result.booleanValue ? @"yes" : @"no");
    }
    return result.booleanValue && error == nil;
}

static NSString *BundleIDForTerminalProgram(NSString *program) {
    NSString *lower = program.lowercaseString;
    if ([lower isEqualToString:@"apple_terminal"]) return @"com.apple.Terminal";
    if ([lower containsString:@"iterm"]) return @"com.googlecode.iterm2";
    if ([lower isEqualToString:@"vscode"]) return @"com.microsoft.VSCode";
    if ([lower containsString:@"warp"]) return @"dev.warp.Warp-Stable";
    if ([lower containsString:@"wezterm"]) return @"com.github.wez.wezterm";
    if ([lower containsString:@"ghostty"]) return @"com.mitchellh.ghostty";
    if ([lower isEqualToString:@"rex"]) return CCPetsRexBundleIdentifier;
    return @"";
}

// TERM_PROGRAM=vscode 是整个 VS Code 家族共用的标记：官方 VS Code、Cursor、Windsurf、
// Antigravity 这些分支全都这么写。它认不出具体是哪一个应用，固定映射到 com.microsoft.
// VSCode 就会把所有分支编辑器的回跳打死——那个 bundle ID 在机器上根本没有进程，激活
// 直接失败，点状态卡片毫无反应。家族内部谁是谁只有捕获到的 bundleID 知道。
static BOOL TerminalProgramIsVSCodeFamily(NSString *program) {
    return [program.lowercaseString isEqualToString:@"vscode"];
}

NSArray<NSString *> *TerminalFocusBundleCandidates(NSDictionary *target) {
    if (![target isKindOfClass:NSDictionary.class]) return @[];
    NSString *program = SanitizedShortString(target[@"program"], 64);
    // 已知 TERM_PROGRAM 比“启动瞬间的前台应用”更可靠：VS Code Task 可能在窗口不位于
    // 前台时启动 shell。JetBrains 等没有稳定统一 bundle ID 的宿主才使用捕获值兜底。
    // vscode 家族是例外，那个值分不出分支，只能反过来让捕获值当第一候选。
    NSString *mapped = BundleIDForTerminalProgram(program);
    NSString *captured = SanitizedShortString(target[@"bundleID"], 128);
    NSArray<NSString *> *ordered = TerminalProgramIsVSCodeFamily(program)
        ? @[captured, mapped] : @[mapped, captured];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    for (NSString *candidate in ordered) {
        if (candidate.length == 0 || [candidates containsObject:candidate]) continue;
        [candidates addObject:candidate];
    }
    return candidates;
}

// 没有脚本或插件接口的宿主（如 Warp、未装扩展的 VS Code）退回激活应用。activateWithOptions:
// 在 macOS 14 起走协作式激活：状态卡是 NonactivatingPanel，桌宠自己不在前台，请求可能
// 被系统拒绝，窗口在别的桌面时更是不会切过去。改走和点 Dock 图标同一条路，让系统负责
// 切到应用窗口所在的桌面；拿不到 bundleURL 时才退回旧接口。
static BOOL ActivateApplicationAcrossSpaces(NSRunningApplication *application) {
    NSURL *bundleURL = application.bundleURL;
    if (bundleURL) {
        NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
        configuration.activates = YES;
        configuration.addsToRecentItems = NO;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:bundleURL configuration:configuration
            completionHandler:nil];
        return YES;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [application activateWithOptions:
        NSApplicationActivateAllWindows | NSApplicationActivateIgnoringOtherApps];
#pragma clang diagnostic pop
}

static BOOL ActivateRunningApplication(NSString *bundleID) {
    NSRunningApplication *application =
        [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID].firstObject;
    return application && ActivateApplicationAcrossSpaces(application);
}

BOOL ActivateTerminalFocusTarget(NSDictionary *target) {
    if (CCPetsRequestIDETerminalFocus(target)) return YES;
    if (CCPetsRequestVSCodeTerminalFocus(target)) return YES;
    target = TerminalFocusTargetWithRexBlock(target);
    if (CCPetsRequestRexFocus(target, ^{ ActivateRunningApplication(CCPetsRexBundleIdentifier); })) return YES;
    NSString *tty = SanitizedShortString(target[@"tty"], 64);
    // 候选按优先级往下试，没在运行的直接跳过：映射值和捕获值总有一个指向真正承载
    // 会话的那个应用，卡在第一个候选上就会白白丢掉一次可用的回跳。
    for (NSString *bundleID in TerminalFocusBundleCandidates(target)) {
        if (RunTerminalSelectionScript(bundleID, tty)) return YES;
        NSRunningApplication *application =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID].firstObject;
        if (!application) continue;
        return ActivateApplicationAcrossSpaces(application);
    }
    return NO;
}

#pragma mark - Codex 共享服务下的会话 → 终端配对

// Codex 共享服务拉起的 hook 不知道会话在哪个终端（见 TerminalFocusRunsUnderSharedAgentHost）。
// 能确定的只有两头：codex-with-pet 启动时知道自己的终端、工作目录和时刻；hook 知道会话 ID，
// 会话记录（rollout）的第一行又记着会话的工作目录和创建时刻。CLI 启动后可能还要等网络
// 初始化，不能按包装脚本的启动先后猜测归属。多个候选时读取本机 TUI 就绪日志的 PID，
// 仅在会话创建前后一秒内存在唯一就绪候选时配对；信息不足就留空，之后的 Hook 可再试。
static const NSUInteger CodexLaunchThreadLimit = 32;
static const NSTimeInterval CodexClientReadyWindow = 1.0;
static const NSTimeInterval CodexResumeClientReadyAfterConnection = 5.0;

// pid 会被复用，只看 kill(pid, 0) 可能把登记套到一个毫不相干的新进程上。启动时刻对得上才算同一个。
static BOOL CodexLaunchIsAlive(NSDictionary *entry) {
    pid_t pid = (pid_t)[entry[@"pid"] intValue];
    if (pid <= 1) return NO;
    NSTimeInterval started = CCPetsProcessStartedAt(pid);
    return started > 0 && started == [entry[@"processStartedAt"] doubleValue];
}

static int LockCodexLaunchRegistry(void) {
    NSString *path = CodexLaunchRegistryLockPath();
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    int descriptor = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR);
    if (descriptor < 0) return -1;
    // 同 Claude 额度文件的写锁：拿不到就放弃这一次，hook 不能被一个卡住的写者挂住。
    for (int attempt = 0; attempt < 50; attempt++) {
        if (flock(descriptor, LOCK_EX | LOCK_NB) == 0) return descriptor;
        if (errno != EWOULDBLOCK) break;
        usleep(20 * 1000);
    }
    close(descriptor);
    return -1;
}

static void UnlockCodexLaunchRegistry(int descriptor) {
    flock(descriptor, LOCK_UN);
    close(descriptor);
}

// 读出来时顺手丢掉已经退出的 CLI：它们不可能再是任何新会话的终端。
static NSMutableDictionary<NSString *, NSDictionary *> *LoadLiveCodexLaunches(void) {
    NSData *data = [NSData dataWithContentsOfFile:CodexLaunchRegistryPath()];
    id value = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSMutableDictionary *launches = [NSMutableDictionary dictionary];
    if (![value isKindOfClass:NSDictionary.class]) return launches;
    [(NSDictionary *)value enumerateKeysAndObjectsUsingBlock:^(id key, id entry, BOOL *stop) {
        if ([key isKindOfClass:NSString.class] && [entry isKindOfClass:NSDictionary.class] &&
            CodexLaunchIsAlive(entry)) launches[key] = entry;
    }];
    return launches;
}

static NSDictionary *CodexLaunchTarget(NSDictionary *launch) {
    NSMutableDictionary *target = [launch[@"terminal"] mutableCopy];
    if (!target.count) return @{};
    target[@"clientPid"] = launch[@"pid"];
    target[@"clientStartedAt"] = launch[@"processStartedAt"];
    return target;
}

static NSString *CodexPairingHome(void) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *home = env[@"CC_PETS_PROFILE_HOME"];
    if (!home.isAbsolutePath) home = env[@"CODEX_HOME"];
    if (!home.isAbsolutePath) home = DefaultCodexHomeDirectory();
    return home.stringByStandardizingPath.stringByResolvingSymlinksInPath;
}

static BOOL LaunchUsesHome(NSDictionary *entry, NSString *home) {
    return !entry[@"home"] || [entry[@"home"] isEqual:home];
}

// 无 home 的旧登记可以由本账号日志中的真实 PID 认领。只有默认账号兼容旧目录和缓存。
static BOOL LaunchHasKnownHome(NSDictionary *launch, NSString *home) {
    return launch[@"home"] || [home isEqual:DefaultCodexHomeDirectory().stringByResolvingSymlinksInPath];
}

BOOL CodexHasRegisteredLaunch(void) {
    NSString *home = CodexPairingHome();
    for (NSDictionary *launch in LoadLiveCodexLaunches().allValues) {
        if (LaunchUsesHome(launch, home)) return YES;
    }
    return NO;
}

static void SaveCodexLaunches(NSDictionary *launches) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:launches options:0 error:nil];
    NSString *path = CodexLaunchRegistryPath();
    if (json && [json writeToFile:path options:NSDataWritingAtomic error:nil]) {
        chmod(path.fileSystemRepresentation, S_IRUSR | S_IWUSR);
    }
}

BOOL RegisterCodexLaunchForProcess(pid_t pid, NSString *cwd, NSDictionary *terminal,
    NSTimeInterval launchedAt) {
    NSTimeInterval processStartedAt = CCPetsProcessStartedAt(pid);
    if (processStartedAt <= 0 || cwd.length == 0 || terminal.count == 0) return NO;
    int lock = LockCodexLaunchRegistry();
    if (lock < 0) return NO;
    NSMutableDictionary *launches = LoadLiveCodexLaunches();
    launches[[NSString stringWithFormat:@"%d", pid]] = @{
        @"pid": @(pid),
        @"processStartedAt": @(processStartedAt),
        @"launchedAt": @(launchedAt),
        @"home": (NSProcessInfo.processInfo.environment[@"CODEX_HOME"] ?: DefaultCodexHomeDirectory()).stringByStandardizingPath.stringByResolvingSymlinksInPath,
        @"cwd": cwd.stringByStandardizingPath,
        @"terminal": terminal,
        @"threads": @[]
    };
    SaveCodexLaunches(launches);
    UnlockCodexLaunchRegistry(lock);
    return YES;
}

// codex-with-pet 在 exec 真正的 codex 之前调用；exec 不换 pid，所以父进程就是之后的 CLI。
int RegisterCodexLaunch(void) {
    RegisterCodexLaunchForProcess(getppid(), NSFileManager.defaultManager.currentDirectoryPath,
        TerminalFocusTargetFromEnvironment(), NSDate.date.timeIntervalSince1970);
    return EXIT_SUCCESS;
}

// 会话记录按 sessions/YYYY/MM/DD/rollout-<时间>-<会话 ID>.jsonl 存放，目录名字典序即时间序。
// 刚开始收事件的会话一定在最近几天的目录里；resume 的旧会话找不到也没关系，按工作目录兜底。
static NSString *CodexRolloutPathForThread(NSString *thread, NSString *codexHome) {
    NSString *sessions = [(codexHome.length > 0 ? codexHome : DefaultCodexHomeDirectory())
        stringByAppendingPathComponent:@"sessions"];
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *suffix = [NSString stringWithFormat:@"-%@.jsonl", thread];
    NSUInteger examinedDays = 0;
    NSArray *(^descending)(NSString *) = ^NSArray *(NSString *directory) {
        return [[files contentsOfDirectoryAtPath:directory error:nil]
            sortedArrayUsingSelector:@selector(compare:)].reverseObjectEnumerator.allObjects ?: @[];
    };
    for (NSString *year in descending(sessions)) {
        NSString *yearPath = [sessions stringByAppendingPathComponent:year];
        for (NSString *month in descending(yearPath)) {
            NSString *monthPath = [yearPath stringByAppendingPathComponent:month];
            for (NSString *day in descending(monthPath)) {
                if (++examinedDays > 7) return nil;
                NSString *dayPath = [monthPath stringByAppendingPathComponent:day];
                for (NSString *name in [files contentsOfDirectoryAtPath:dayPath error:nil]) {
                    if ([name hasSuffix:suffix]) return [dayPath stringByAppendingPathComponent:name];
                }
            }
        }
    }
    return nil;
}

// 第一行是 session_meta，带 cwd 和创建时刻；它里面有完整的系统提示词，可能很长，读到换行为止。
static NSDictionary *CodexThreadMeta(NSString *thread, NSDictionary *payload, NSString *codexHome) {
    NSString *path = [payload[@"transcript_path"] isKindOfClass:NSString.class]
        ? payload[@"transcript_path"] : nil;
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        path = CodexRolloutPathForThread(thread, codexHome);
    }
    NSFileHandle *handle = path ? [NSFileHandle fileHandleForReadingAtPath:path] : nil;
    NSMutableData *line = [NSMutableData data];
    while (handle && line.length < 8 * 1024 * 1024) {
        NSData *chunk = [handle readDataOfLength:64 * 1024];
        if (chunk.length == 0) break;
        NSRange newline = [chunk rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0
            range:NSMakeRange(0, chunk.length)];
        if (newline.location != NSNotFound) {
            [line appendData:[chunk subdataWithRange:NSMakeRange(0, newline.location)]];
            break;
        }
        [line appendData:chunk];
    }
    [handle closeFile];
    id root = line.length > 0 ? [NSJSONSerialization JSONObjectWithData:line options:0 error:nil] : nil;
    NSDictionary *meta = [root isKindOfClass:NSDictionary.class] &&
        [root[@"payload"] isKindOfClass:NSDictionary.class] ? root[@"payload"] : @{};
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    NSString *cwd = [meta[@"cwd"] isKindOfClass:NSString.class] ? meta[@"cwd"]
        : ([payload[@"cwd"] isKindOfClass:NSString.class] ? payload[@"cwd"] : nil);
    if (cwd.length > 0) result[@"cwd"] = cwd.stringByStandardizingPath;
    if ([meta[@"timestamp"] isKindOfClass:NSString.class]) {
        NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime |
            NSISO8601DateFormatWithFractionalSeconds;
        NSDate *created = [formatter dateFromString:meta[@"timestamp"]];
        if (!created) {
            formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
            created = [formatter dateFromString:meta[@"timestamp"]];
        }
        if (created) result[@"createdAt"] = @(created.timeIntervalSince1970);
    }
    return result;
}

// Codex 的本机日志记录每个 TUI 的就绪时刻和带 PID 的 process_uuid。
// 初始会话可能先于首帧就绪（0.167.1 实测晚约 1.56ms 才记录就绪），不能要求就绪
// 一定早于会话创建。在整个窗口内检查唯一性，避免两侧各有一个候选时误配；
// SQL 的秒级范围与下面的精确时间过滤必须使用相同的上下界。
// 只读这一类元数据，不读取提示词、输出或 HTTP 日志。内部日志格式改变、日志尚未落盘、
// 多个客户端同时就绪时都不能猜测；sqlite 的读锁等待和返回条数也有上限。
static int CodexLogQueryExpired(void *context) {
    return CFAbsoluteTimeGetCurrent() > *(CFAbsoluteTime *)context;
}

static sqlite3 *OpenCodexLogs(NSString *codexHome) {
    NSString *path = [(codexHome.length ? codexHome : DefaultCodexHomeDirectory())
        stringByAppendingPathComponent:@"logs_2.sqlite"];
    sqlite3 *database = NULL;
    if (sqlite3_open_v2(path.fileSystemRepresentation, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        if (database) sqlite3_close(database);
        return NULL;
    }
    sqlite3_busy_timeout(database, 50);
    return database;
}

static NSString *RegisteredCodexLaunchForClient(const char *process, NSDictionary<NSString *, NSDictionary *> *launches,
    NSArray<NSString *> *candidates, NSTimeInterval readyAt) {
    if (!process || strncmp(process, "pid:", 4) != 0) return nil;
    char *end;
    long client = strtol(process + 4, &end, 10);
    if (*end != ':' || client <= 1 || client > INT_MAX) return nil;
    // With npm installs, the registered Node launcher is the parent of the native TUI.
    pid_t pid = (pid_t)client;
    for (NSUInteger depth = 0; depth < 8 && pid > 1; depth++) {
        NSString *key = [NSString stringWithFormat:@"%d", pid];
        NSDictionary *launch = launches[key];
        if (launch) {
            return [candidates containsObject:key] && readyAt >= [launch[@"processStartedAt"] doubleValue] &&
                readyAt >= [launch[@"launchedAt"] doubleValue] ? key : nil;
        }
        struct kinfo_proc info;
        if (!ProcessInfoForPID(pid, &info)) break;
        struct timeval started = info.kp_proc.p_starttime;
        if (readyAt < started.tv_sec + started.tv_usec / 1e6) break;
        pid = info.kp_eproc.e_ppid;
    }
    return nil;
}

// Codex 0.180 的 TUI 不再把首帧写入 logs_2.sqlite。每个 TUI 在启动时打开自己的
// log/tui/<uuid>.1.log。只看写入进程及文件创建时间，不读对话内容，也不把轮转当作启动。
static NSTimeInterval CodexTUILogCreatedAt(pid_t pid, NSString *directory) {
    struct proc_fdinfo descriptors[256];
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, descriptors, sizeof(descriptors));
    if (bytes <= 0) return 0;
    for (size_t i = 0; i < (size_t)bytes / sizeof(*descriptors); i++) {
        if (descriptors[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath info;
        if (proc_pidfdinfo(pid, descriptors[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &info, sizeof(info)) != sizeof(info) ||
            !(info.pfi.fi_openflags & FWRITE)) continue;
        const struct vinfo_stat *file = &info.pvip.vip_vi.vi_stat;
        if (!S_ISREG(file->vst_mode)) continue;
        NSString *path = [NSString stringWithUTF8String:info.pvip.vip_path];
        NSString *name = path.lastPathComponent;
        if (name.length != 42 || ![name hasSuffix:@".1.log"] ||
            ![path.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath isEqual:directory] ||
            ![[NSUUID alloc] initWithUUIDString:[name substringToIndex:36]]) continue;
        return file->vst_birthtime + file->vst_birthtimensec / 1e9;
    }
    return 0;
}

static NSTimeInterval CodexTUIReadyAt(NSDictionary *launch, NSString *directory) {
    pid_t pid = [launch[@"pid"] intValue];
    NSTimeInterval ready = CodexTUILogCreatedAt(pid, directory);
    // 旧 npm 包由 Node 拉起原生 TUI。仅检查直接子进程，避免认领嵌套的 CLI。
    char name[MAXCOMLEN + 1] = {0};
    if (!ready && proc_name(pid, name, sizeof(name)) > 0 && !strcmp(name, "node")) {
        pid_t children[32];
        int count = proc_listchildpids(pid, children, sizeof(children));
        for (int i = 0; i < count && i < 32; i++) {
            NSTimeInterval childReady = CodexTUILogCreatedAt(children[i], directory);
            if (!childReady || childReady < CCPetsProcessStartedAt(children[i])) continue;
            if (ready) return 0;
            ready = childReady;
        }
    }
    return ready >= [launch[@"processStartedAt"] doubleValue] && ready >= [launch[@"launchedAt"] doubleValue] ? ready : 0;
}

static NSString *CodexLaunchNearLogEvent(NSDictionary<NSString *, NSDictionary *> *launches,
    NSArray<NSString *> *candidates, NSNumber *referenceAt, NSTimeInterval before, NSTimeInterval after, NSString *codexHome, BOOL configLoad, BOOL *ambiguous) {
    if (candidates.count == 0 || referenceAt.doubleValue <= 0) return nil;
    NSMutableSet<NSString *> *matches = [NSMutableSet set];
    NSTimeInterval earliestReadyAt = referenceAt.doubleValue - before;
    NSTimeInterval latestReadyAt = referenceAt.doubleValue + after;
    if (!configLoad) {
        NSString *directory = [codexHome stringByAppendingPathComponent:@"log/tui"].stringByResolvingSymlinksInPath;
        for (NSString *key in candidates) {
            NSDictionary *launch = launches[key];
            if ([launch[@"launchedAt"] doubleValue] > latestReadyAt) continue;
            NSTimeInterval ready = CodexTUIReadyAt(launch, directory);
            if (ready > 0 && ready >= earliestReadyAt && ready <= latestReadyAt) [matches addObject:key];
        }
    }
    // 新旧客户端可以共存，合并两种来源后再判断是否唯一。
    sqlite3 *database = OpenCodexLogs(codexHome);
    if (!database) {
        if (ambiguous) *ambiguous = matches.count > 1;
        return matches.count == 1 ? matches.anyObject : nil;
    }
    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 0.15;
    sqlite3_progress_handler(database, 1000, CodexLogQueryExpired, &deadline);
    sqlite3_stmt *statement = NULL;
    const char *query = configLoad
        ? "SELECT ts, ts_nanos, process_uuid FROM logs WHERE ts BETWEEN ? AND ? "
          "AND target = 'codex_config::loader::layer_io' LIMIT 128"
        : "SELECT ts, ts_nanos, process_uuid FROM logs "
        "WHERE ts BETWEEN ? AND ? AND target = 'codex_tui::app::startup' "
        "AND feedback_log_body LIKE 'tui startup initial frame scheduled%' LIMIT 128";
    BOOL complete = NO;
    if (sqlite3_prepare_v2(database, query, -1, &statement, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(statement, 1, (sqlite3_int64)floor(earliestReadyAt));
        sqlite3_bind_int64(statement, 2, (sqlite3_int64)ceil(latestReadyAt));
        int result;
        NSUInteger rows = 0;
        while ((result = sqlite3_step(statement)) == SQLITE_ROW) {
            rows++;
            double readyAt = sqlite3_column_int64(statement, 0) + sqlite3_column_int64(statement, 1) / 1e9;
            if (readyAt < earliestReadyAt || readyAt > latestReadyAt) continue;
            const char *process = (const char *)sqlite3_column_text(statement, 2);
            NSString *key = RegisteredCodexLaunchForClient(process, launches, candidates, readyAt);
            if (key) [matches addObject:key];
        }
        complete = result == SQLITE_DONE && rows < 128;
    }
    if (statement) sqlite3_finalize(statement);
    sqlite3_close(database);
    if (ambiguous) *ambiguous = !complete || matches.count > 1;
    return complete && matches.count == 1 ? matches.anyObject : nil;
}

// 在 TUI 里用 /resume（或不带会话 ID 的 codex resume）接上旧会话时，命令行里没有会话 ID，
// 会话创建时刻也远早于 TUI 就绪。共享后台的日志记着是哪条 codex-tui 连接发起了 thread/resume；
// 同一后台进程里这条连接最早的日志可能比 TUI 首帧早几秒，用它作为匹配首帧的时间基准。
// 桌面端连接的 client_name 不是 codex-tui，不会被配到终端上。
static NSNumber *CodexThreadClientConnectedAt(NSString *thread, NSTimeInterval earliest, NSString *codexHome, double *requestAt, BOOL *otherClient) {
    if (thread.length == 0 || !(earliest > 0)) return nil;
    sqlite3 *database = OpenCodexLogs(codexHome);
    if (!database) return nil;
    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 0.15;
    sqlite3_progress_handler(database, 1000, CodexLogQueryExpired, &deadline);
    sqlite3_stmt *statement = NULL;
    double resumedAt = 0;
    NSString *process = nil, *connection = nil;
    const char *resumeQuery = "SELECT ts, ts_nanos, process_uuid, feedback_log_body FROM logs "
        "WHERE thread_id = ? AND ((feedback_log_body LIKE '%rpc.method=\"thread/resume\"%' "
        "OR feedback_log_body LIKE '%rpc.method=\"thread/start\"%' OR feedback_log_body LIKE '%rpc.method=\"thread/fork\"%') "
        "AND feedback_log_body LIKE '%app_server.client_name=%' "
        "OR (target = 'codex_app_server::request_processors::thread_lifecycle' "
        "AND feedback_log_body LIKE 'composing running thread resume response thread_id=%')) "
        "ORDER BY ts DESC, ts_nanos DESC LIMIT 1";
    if (sqlite3_prepare_v2(database, resumeQuery, -1, &statement, NULL) == SQLITE_OK) {
        sqlite3_bind_text(statement, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(statement) == SQLITE_ROW) {
            resumedAt = sqlite3_column_int64(statement, 0) + sqlite3_column_int64(statement, 1) / 1e9;
            const char *uuid = (const char *)sqlite3_column_text(statement, 2);
            const char *body = (const char *)sqlite3_column_text(statement, 3);
            process = uuid ? @(uuid) : nil;
            NSString *text = body ? @(body) : nil;
            NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:
                @"app_server\\.connection_id=([0-9]{1,9})[ }]" options:0 error:nil];
            NSTextCheckingResult *match = text ? [pattern firstMatchInString:text options:0
                range:NSMakeRange(0, text.length)] : nil;
            *otherClient = [text containsString:@"app_server.client_name="] &&
                ![text containsString:@"app_server.client_name=\"codex-tui\""];
            if (match && !*otherClient) connection = [text substringWithRange:[match rangeAtIndex:1]];
            *requestAt = resumedAt;
        }
    }
    if (statement) sqlite3_finalize(statement);
    statement = NULL;
    NSNumber *connectedAt = nil;
    // 连接号只在同一个后台进程内唯一，所以按 process_uuid 限定；时间下界是候选终端的登记时刻。
    if (process.length > 0 && connection.length > 0 && resumedAt >= earliest) {
        const char *startQuery = "SELECT ts, ts_nanos FROM logs WHERE ts BETWEEN ? AND ? AND process_uuid = ? "
            "AND (feedback_log_body LIKE ? OR feedback_log_body LIKE ?) ORDER BY ts, ts_nanos LIMIT 1";
        if (sqlite3_prepare_v2(database, startQuery, -1, &statement, NULL) == SQLITE_OK) {
            NSString *spaced = [NSString stringWithFormat:@"%%app_server.connection_id=%@ %%", connection];
            NSString *closed = [NSString stringWithFormat:@"%%app_server.connection_id=%@}%%", connection];
            sqlite3_bind_int64(statement, 1, (sqlite3_int64)floor(earliest));
            sqlite3_bind_int64(statement, 2, (sqlite3_int64)ceil(resumedAt));
            sqlite3_bind_text(statement, 3, process.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(statement, 4, spaced.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(statement, 5, closed.UTF8String, -1, SQLITE_TRANSIENT);
            if (sqlite3_step(statement) == SQLITE_ROW) {
                connectedAt = @(sqlite3_column_int64(statement, 0) + sqlite3_column_int64(statement, 1) / 1e9);
            }
        }
        if (statement) sqlite3_finalize(statement);
    }
    sqlite3_close(database);
    return connectedAt;
}

// 新版 TUI 在进入会话时更新时间戳。它也会在重新打开已有 thread 时更新，
// 因而可以区分同一 thread 在两个仍存活的终端之间迁移，与 rollout 的创建目录无关。
static NSDictionary *CodexTUIReferenceAttributes(NSString *thread, NSString *home) {
    if (![thread isEqual:thread.lastPathComponent] || [thread hasPrefix:@"."]) return nil;
    NSString *path = [[home stringByAppendingPathComponent:@"tui-thread-reference-capabilities"]
        stringByAppendingPathComponent:thread];
    return [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
}

// 共享后台重启时，原 TUI 会在几秒内重连并更新引用时间，但不会重写首帧。
// 即使 SQLite 的请求已被轮换，也只恢复重启前唯一且与首次进入该会话时间相符的 TUI。
static NSString *CodexReconnectedLaunch(NSDictionary *launches, NSString *home,
    NSDictionary *attributes, NSTimeInterval reference) {
    NSTimeInterval created = attributes.fileCreationDate.timeIntervalSince1970;
    if (created <= 0 || reference - created <= CodexClientReadyWindow) return nil;
    NSString *daemon = [home stringByAppendingPathComponent:@"app-server-daemon/daemon.pid"];
    NSDate *started = [NSFileManager.defaultManager attributesOfItemAtPath:daemon error:nil].fileModificationDate;
    double restart = started.timeIntervalSince1970;
    if (created >= restart || reference < restart || reference - restart > 10) return nil;
    NSString *only = nil;
    for (NSString *key in launches) {
        if ([launches[key][@"launchedAt"] doubleValue] > reference) continue;
        if (only) return nil;
        only = key;
    }
    if (!only) return nil;
    NSString *directory = [home stringByAppendingPathComponent:@"log/tui"].stringByResolvingSymlinksInPath;
    NSTimeInterval ready = CodexTUIReadyAt(launches[only], directory);
    return ready > 0 && ready < restart && fabs(ready - created) <= CodexClientReadyWindow ? only : nil;
}

static BOOL ExplicitlyResumesThread(NSDictionary *launch, NSString *thread) {
    NSArray *args = ProcessArguments([launch[@"pid"] intValue]);
    NSUInteger resume = [args indexOfObject:@"resume"];
    if (resume == NSNotFound) return NO;
    for (NSUInteger index = resume + 1; index < args.count; index++) {
        if ([args[index] isEqual:thread]) return YES;
        // Options that take a value, e.g. --cd and --config, can precede the ID.
        if ([@[@"-C", @"--cd", @"-c", @"--config", @"-m", @"--model", @"-p", @"--profile",
            @"--add-dir", @"--enable", @"--disable", @"-s", @"--sandbox", @"-a", @"--ask-for-approval"]
            containsObject:args[index]]) index++;
        else if (![args[index] hasPrefix:@"-"]) break;
    }
    return NO;
}

static NSString *ChooseCodexLaunch(NSDictionary *launches, NSString *thread, NSDictionary *payload,
    NSString *home, NSString *cached, NSDictionary *attributes, BOOL *detached, NSTimeInterval *attachmentAt) {
    NSDate *modified = attributes.fileModificationDate;
    NSNumber *reference = modified ? @(modified.timeIntervalSince1970) : nil;
    NSArray *candidates = launches.allKeys;
    NSString *explicit = nil;
    double latestLaunch = 0, earliest = DBL_MAX;
    for (NSString *key in candidates) {
        NSDictionary *entry = launches[key];
        double at = [entry[@"launchedAt"] doubleValue];
        earliest = MIN(earliest, at);
        if (at > latestLaunch && LaunchHasKnownHome(entry, home) && ExplicitlyResumesThread(entry, thread)) {
            explicit = key;
            latestLaunch = at;
        }
    }
    double requestAt = 0;
    BOOL otherClient = NO;
    NSNumber *connected = CodexThreadClientConnectedAt(thread, earliest, home, &requestAt, &otherClient);
    *attachmentAt = MAX(reference.doubleValue, MAX(requestAt, latestLaunch));
    if (otherClient && requestAt >= MAX(latestLaunch, reference.doubleValue)) {
        *detached = YES;
        return nil;
    }
    if (explicit && latestLaunch > MAX(requestAt, reference.doubleValue)) return explicit;
    if (reference && !otherClient && requestAt <= reference.doubleValue + CodexClientReadyWindow &&
        (!connected || fabs(connected.doubleValue - reference.doubleValue) <= CodexClientReadyWindow)) {
        NSString *reconnected = CodexReconnectedLaunch(launches, home, attributes, reference.doubleValue);
        if (reconnected && (!cached || [cached isEqual:reconnected])) return reconnected;
    }
    // A newer title reference supersedes both an old RPC and a cached command line.
    if (connected && (!reference || requestAt >= reference.doubleValue - 1)) {
        NSString *key = CodexLaunchNearLogEvent(launches, candidates, connected,
            CodexClientReadyWindow, CodexResumeClientReadyAfterConnection, home, NO, NULL);
        if (key) return key;
    }
    if (cached && reference && [launches[cached][@"references"][thread] isEqual:reference] &&
        requestAt <= reference.doubleValue) return cached;
    if (reference && requestAt <= reference.doubleValue + CodexClientReadyWindow) {
        // Recent clients reload configuration immediately before entering the thread.
        // Use the TUI marker and a single registered client PID within that short window.
        BOOL ambiguous = NO;
        NSString *key = CodexLaunchNearLogEvent(launches, candidates, reference, 0.25, 0, home, YES, &ambiguous);
        if (ambiguous) return nil;
        if (!key) key = CodexLaunchNearLogEvent(launches, candidates, reference, 1, 1, home, NO, &ambiguous);
        if (ambiguous) return nil;
        if (key) return key;
    }
    double previousAttachment = cached ? [launches[cached][@"references"][thread] doubleValue] : 0;
    if (explicit && (!previousAttachment || latestLaunch >= previousAttachment) && !otherClient) {
        return explicit;
    }
    if (reference || requestAt > 0) return nil;
    if (cached) return cached;
    NSDictionary *meta = CodexThreadMeta(thread, payload, home);
    NSMutableArray *sameDirectory = [NSMutableArray array];
    for (NSString *key in candidates) {
        if (LaunchHasKnownHome(launches[key], home) && [launches[key][@"cwd"] isEqual:meta[@"cwd"]]) [sameDirectory addObject:key];
    }
    NSString *initial = CodexLaunchNearLogEvent(launches, sameDirectory, meta[@"createdAt"],
        CodexClientReadyWindow, CodexClientReadyWindow, home, NO, NULL);
    if (initial) return initial;
    if (sameDirectory.count != 1) return nil;
    NSString *only = sameDirectory.firstObject;
    // A newer client in another directory could have resumed the old conversation.
    for (NSString *key in candidates) {
        if (![key isEqual:only] && meta[@"createdAt"] &&
            [launches[key][@"launchedAt"] doubleValue] > [meta[@"createdAt"] doubleValue]) return nil;
    }
    return CodexLaunchTarget(launches[only])[@"bridgeTitleToken"] ? nil : only;
}

// A shared daemon sends SessionEnd without the originating client PID. If another
// live terminal took over this thread, defer teardown while that terminal still owns it.
static NSDictionary *CodexHookTarget(NSDictionary *launch, NSString *thread, NSString *event) {
    NSDictionary *target = CodexLaunchTarget(launch);
    if (![event isEqual:@"SessionEnd"] || ![launch[@"transferredThread"] isEqual:thread]) return target;
    NSMutableDictionary *retained = [target mutableCopy];
    retained[@"deferredSessionEnd"] = @YES;
    return retained;
}

static NSDictionary *CodexLaunchTerminalAtHome(NSString *thread, NSDictionary *payload, NSString *home, BOOL *pending) {
    if (pending) *pending = NO;
    if (!thread.length) return @{};
    int lock = LockCodexLaunchRegistry();
    if (lock < 0) {
        if (pending) *pending = YES;
        return nil;
    }
    @try {
        NSMutableDictionary *registry = LoadLiveCodexLaunches();
        NSMutableDictionary *launches = [NSMutableDictionary dictionary];
        NSString *cached = nil;
        for (NSString *key in registry) {
            NSDictionary *entry = registry[key];
            if (!LaunchUsesHome(entry, home)) continue;
            launches[key] = entry;
            if (LaunchHasKnownHome(entry, home) && [entry[@"threads"] containsObject:thread]) cached = key;
        }
        if (!launches.count) return @{};
        NSDictionary *attributes = CodexTUIReferenceAttributes(thread, home);
        NSDate *modified = attributes.fileModificationDate;
        NSNumber *reference = modified ? @(modified.timeIntervalSince1970) : nil;
        NSString *event = payload[@"hook_event_name"];
        BOOL interactive = !event || [event isEqual:@"SessionStart"] || [event isEqual:@"UserPromptSubmit"];
        BOOL foreground = cached && [[registry[cached][@"threads"] lastObject] isEqual:thread];
        if (foreground && !interactive && (!reference || [registry[cached][@"references"][thread] isEqual:reference])) {
            return CodexHookTarget(registry[cached], thread, event);
        }

        BOOL detached = NO;
        NSTimeInterval attachmentAt = 0;
        NSString *key = ChooseCodexLaunch(launches, thread, payload, home, cached, attributes, &detached, &attachmentAt);
        if (!key && !detached) {
            // A reconnect can reuse the live TUI without producing a new startup log.
            // Keep the evidence for later retries; only expose its last foreground thread.
            if (pending) *pending = YES;
            return foreground ? CodexHookTarget(registry[cached], thread, event) : @{};
        }
        if (!key && !cached) return @{};
        BOOL claim = [event isEqual:@"SessionStart"] || [event isEqual:@"UserPromptSubmit"];
        NSString *transferred = key ? registry[key][@"transferredThread"] : nil;
        BOOL changedForeground = claim && transferred && ![thread isEqual:transferred];
        // A late hook or card click for an old thread must not steal the foreground.
        NSString *current = key ? [registry[key][@"threads"] lastObject] : nil;
        double foregroundAt = key ? [registry[key][@"foregroundAt"] doubleValue] : 0;
        if (current && ![current isEqual:thread] &&
            ((attachmentAt > 0 && attachmentAt <= foregroundAt) ||
             (!attachmentAt && !claim && [cached isEqual:key]))) return @{};
        if (foreground && [cached isEqual:key] && !changedForeground &&
            (!reference || [registry[key][@"references"][thread] isEqual:reference])) {
            if (attachmentAt <= foregroundAt) return CodexHookTarget(registry[key], thread, event);
        }
        for (NSString *candidate in launches) {
            NSDictionary *old = registry[candidate];
            BOOL chosen = [candidate isEqual:key];
            if (!chosen && ![old[@"threads"] containsObject:thread]) continue;
            NSMutableDictionary *entry = [old mutableCopy];
            NSMutableArray *threads = [entry[@"threads"] mutableCopy];
            NSMutableDictionary *references = [entry[@"references"] mutableCopy] ?: [NSMutableDictionary dictionary];
            [threads removeObject:thread];
            [references removeObjectForKey:thread];
            if ([entry[@"transferredThread"] isEqual:thread] && !chosen) [entry removeObjectForKey:@"transferredThread"];
            if (chosen) {
                entry[@"foregroundAt"] = @(MAX(attachmentAt, foregroundAt));
                entry[@"home"] = home;
                if (cached && ![cached isEqual:key]) entry[@"transferredThread"] = thread;
                else if (changedForeground) [entry removeObjectForKey:@"transferredThread"];
                [threads addObject:thread];
                if (reference) references[thread] = reference;
                if (threads.count > CodexLaunchThreadLimit) {
                    [references removeObjectForKey:threads.firstObject];
                    [threads removeObjectAtIndex:0];
                }
            }
            entry[@"threads"] = threads;
            entry[@"references"] = references;
            registry[candidate] = entry;
        }
        SaveCodexLaunches(registry);
        return key ? CodexHookTarget(registry[key], thread, event) : @{};
    } @finally {
        UnlockCodexLaunchRegistry(lock);
    }
}

NSDictionary *CodexLaunchTerminalForThread(NSString *thread, NSDictionary *payload) {
    return ResolveCodexLaunchTerminal(thread, payload, NULL);
}

NSDictionary *ResolveCodexLaunchTerminal(NSString *thread, NSDictionary *payload, BOOL *pending) {
    return CodexLaunchTerminalAtHome(thread, payload, CodexPairingHome(), pending);
}

NSDictionary *CodexTerminalForRecordedSession(NSDictionary *record) {
    NSString *home = record[@"codexHome"];
    if (![record[@"provider"] isEqual:@"Codex"] || ![home isKindOfClass:NSString.class] || !home.isAbsolutePath) return nil;
    NSDictionary *payload = @{@"cwd": record[@"cwd"] ?: @"", @"transcript_path": record[@"transcriptPath"] ?: @""};
    return CodexLaunchTerminalAtHome(record[@"session"], payload, home.stringByStandardizingPath.stringByResolvingSymlinksInPath, NULL);
}

NSDictionary *TerminalFocusTargetForHook(NSDictionary *payload, NSString *provider) {
    if (!TerminalFocusRunsUnderSharedAgentHost()) return TerminalFocusTargetFromEnvironment();
    if (![provider isEqualToString:@"Codex"]) return @{};
    return CodexLaunchTerminalForThread(SanitizedShortString(payload[@"session_id"], 128), payload);
}
