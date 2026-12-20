#import "CCPetsRexIntegration.h"
#import "CCPetsCLISupport.h"
#import <AppKit/AppKit.h>

NSString *const CCPetsRexBundleIdentifier = @"com.superlogical.rex";

static const NSTimeInterval RexCommandTimeout = 2;

// ID 会作为命令行参数和 AppleScript 文本使用，只接受 <kind>:<uuid>。
static NSString *RexIdentifier(id value, NSString *kind) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *prefix = [kind stringByAppendingString:@":"];
    if (![value hasPrefix:prefix]) return nil;
    return [[NSUUID alloc] initWithUUIDString:[value substringFromIndex:prefix.length]] ? value : nil;
}

NSString *CCPetsRexBlockForProgram(NSString *program, NSDictionary<NSString *, NSString *> *environment) {
    // 没走包装脚本的会话没有记录 program，看 hook 继承到的 TERM_PROGRAM。
    NSString *terminal = program.length ? program : environment[@"TERM_PROGRAM"];
    if (![terminal.lowercaseString isEqualToString:@"rex"]) return nil;
    return RexIdentifier(environment[@"REX_BLOCK"], @"block");
}

// 桌宠从 Finder 启动时没有终端的 PATH，直接找 Rex 自己安装的命令行工具。
static NSString *RexExecutable(void) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    if (support) [candidates addObject:[support stringByAppendingPathComponent:
        @"com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"]];
    NSURL *app = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:CCPetsRexBundleIdentifier];
    if (app) [candidates addObject:[app.path stringByAppendingPathComponent:@"Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"]];
    for (NSString *path in candidates) {
        if ([NSFileManager.defaultManager isExecutableFileAtPath:path]) return path;
    }
    return nil;
}

static BOOL RunRex(NSString *executable, NSArray<NSString *> *arguments, NSString **output) {
    // 桌宠可能是从某个 Rex 终端里启动的，它继承的 REX_* 说的是那个终端，不是要跳的目标。
    NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
    for (NSString *key in environment.allKeys) {
        if ([key hasPrefix:@"REX_"]) [environment removeObjectForKey:key];
    }
    return CCPetsRun(executable, [@[@"--autostart=false"] arrayByAddingObjectsFromArray:arguments],
        nil, environment, RexCommandTimeout, output, nil) == 0;
}

static NSDictionary *RexJSON(NSString *executable, NSArray<NSString *> *arguments) {
    NSString *output = nil;
    if (!RunRex(executable, arguments, &output)) return nil;
    NSData *data = [output dataUsingEncoding:NSUTF8StringEncoding];
    id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

// 同一个服务可能连着多台设备上的 Rex，只控制本机这个进程。
static NSString *RexClientForProcess(NSString *executable, pid_t app) {
    NSArray *clients = RexJSON(executable, @[@"client", @"ls", @"--json"])[@"clients"];
    if (app <= 0 || ![clients isKindOfClass:NSArray.class]) return nil;
    for (NSDictionary *client in clients) {
        if (![client isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *principal = client[@"principal"], *info = client[@"info"];
        if (![principal isKindOfClass:NSDictionary.class] || ![info isKindOfClass:NSDictionary.class]) continue;
        if ([info[@"kind"] isEqual:@"app"] && [principal[@"pid"] isEqual:@(app)]) return RexIdentifier(client[@"client_id"], @"client");
    }
    return nil;
}

NSString *CCPetsRexSelectBlock(NSString *executable, NSString *block, pid_t app, BOOL *shown) {
    if (shown) *shown = NO;
    if (!executable || !RexIdentifier(block, @"block")) return nil;
    // 分屏 ID 可以当会话参数用，指它当前所在的会话；标签页移动到别的会话后仍然有效。
    NSDictionary *details = RexJSON(executable, @[@"block", @"inspect", block, @"-s", block, @"--json"]);
    NSString *session = RexIdentifier(details[@"session_id"], @"session");
    if (!session || !RunRex(executable, @[@"focus", @"-s", block, block], nil)) return nil;
    // focus 只改服务端的选中状态，App 显示哪个标签页由它自己记着，要另外让它切。
    NSDictionary *placement = [details[@"block"] isKindOfClass:NSDictionary.class] ? details[@"block"] : nil;
    NSString *window = RexIdentifier(placement[@"window_id"], @"window");
    NSString *client = window ? RexClientForProcess(executable, app) : nil;
    BOOL selected = client && RunRex(executable, @[@"-C", client, @"do", @"session.select",
        [@"session_id=" stringByAppendingString:session], [@"window_id=" stringByAppendingString:window]], nil);
    if (shown) *shown = selected;
    return session;
}

BOOL CCPetsRexRemoteControlEnabled(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)CCPetsRexBundleIdentifier);
    return CFPreferencesGetAppBooleanValue(CFSTR("rex.client.remoteControl"),
        (__bridge CFStringRef)CCPetsRexBundleIdentifier, NULL);
}

// Remote Control 没打开时的退路：AppleScript 的 show 能切会话，但不能指定标签页。
// 脚本里的会话 ID 带主机前缀：<主机>/session:<uuid>。
static void ShowRexSession(NSString *session) {
    NSString *source = [NSString stringWithFormat:
        @"tell application id \"%@\"\n"
         "repeat with rexSession in sessions\n"
         "if (remote of rexSession) is false and (id of rexSession) ends with \"/%@\" then\n"
         "show rexSession\n"
         "exit repeat\n"
         "end if\n"
         "end repeat\n"
         "end tell", CCPetsRexBundleIdentifier, session];
    NSDictionary *error = nil;
    [[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:&error];
    if (error) NSLog(@"Rex focus failed: session=%@ error=%@", session, error);
}

BOOL CCPetsRequestRexFocus(NSDictionary *target, void (^activate)(void)) {
    NSString *block = RexIdentifier(target[@"rexBlock"], @"block");
    NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:CCPetsRexBundleIdentifier].firstObject;
    if (!block || !app) return NO;
    pid_t pid = app.processIdentifier;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL shown = NO;
        NSString *session = CCPetsRexSelectBlock(RexExecutable(), block, pid, &shown);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (session && !shown) ShowRexSession(session);
            // Rex 自己请求前置时，如果别的应用在前台，macOS 会拒绝，命令却照样返回成功。
            // 刚被点击的是桌宠，由它来激活才有效。
            activate();
        });
    });
    return YES;
}
