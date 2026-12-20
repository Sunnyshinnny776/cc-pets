#import <Cocoa/Cocoa.h>

// 包装脚本在 Agent 启动时固定下来的终端身份。Hook 子进程继承这些环境变量，
// 因此任务结束时即使用户已经切到别的应用，也不会把目标错记成当前前台窗口。
// 由 Codex 共享服务（app-server --managed-daemon）拉起的 hook 返回空目标，见实现处注释。
NSDictionary *TerminalFocusTargetFromEnvironment(void);
BOOL TerminalFocusRunsUnderSharedAgentHost(void);
// 桌面宿主不使用终端 TTY；事件时间必须属于当前应用实例，避免重启后复活旧会话。
BOOL IsCodexDesktopFocusTarget(NSDictionary *target);
BOOL CodexDesktopFocusTargetIsLive(NSDictionary *target, NSTimeInterval eventTime);
BOOL CodexDesktopApplicationIsRunning(void);
BOOL AntigravityDesktopApplicationIsRunning(void);
// Antigravity App 会话的回跳目标只有 bundleID，没有 TTY。
extern NSString *const CCPetsAntigravityAppBundleIdentifier;
BOOL IsAntigravityDesktopFocusTarget(NSDictionary *target);
// 只读本地聊天索引；YES 为已持久化聊天，NO 为未收录/已归档，nil 为无法确认。
NSNumber *CodexPersistentThreadStatus(NSString *thread, NSString *codexHome);

// hook 用：普通情况同 TerminalFocusTargetFromEnvironment；Codex 共享服务下按会话 ID 找
// codex-with-pet 登记的终端，找不到返回空目标。
NSDictionary *TerminalFocusTargetForHook(NSDictionary *payload, NSString *provider);
// cc-pets --codex-launch：codex-with-pet 在 exec 真正的 codex 之前登记自己的终端。
int RegisterCodexLaunch(void);
BOOL RegisterCodexLaunchForProcess(pid_t pid, NSString *cwd, NSDictionary *terminal,
    NSTimeInterval launchedAt);
NSDictionary *CodexLaunchTerminalForThread(NSString *thread, NSDictionary *payload);
// pending requests a retry; a nonempty provisional target belongs to the live foreground TUI.
NSDictionary *ResolveCodexLaunchTerminal(NSString *thread, NSDictionary *payload, BOOL *pending);
BOOL CodexHasRegisteredLaunch(void);
NSDictionary *CodexTerminalForRecordedSession(NSDictionary *record);

// Terminal / iTerm2 / Ghostty 按 TTY 精确选择；Rex 按分屏 ID、JetBrains IDE 和 VS Code 家族通过
// 插件/扩展异步聚焦。YES 表示已执行或已交给插件处理，其他终端在无扩展模式下激活应用。
BOOL ActivateTerminalFocusTarget(NSDictionary *target);

// Rex 目标缺少分屏 ID 时按 TTY 补上；补不到或不是 Rex 时原样返回。
NSDictionary *TerminalFocusTargetWithRexBlock(NSDictionary *target);

// 回跳目标的候选 bundle ID，按优先级排列，已去重去空。
NSArray<NSString *> *TerminalFocusBundleCandidates(NSDictionary *target);

// 供包装脚本在 exec Agent 之前捕获承载终端的应用。
NSString *FrontmostApplicationBundleIdentifier(void);
