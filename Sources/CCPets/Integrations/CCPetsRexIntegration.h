#import <Foundation/Foundation.h>

extern NSString *const CCPetsRexBundleIdentifier;

// Rex 给每个终端设置的 REX_BLOCK（形如 block:<uuid>）。从 Rex 里打开的其他终端会继承这个变量，
// 所以 program 不是 rex 时返回 nil。
NSString *CCPetsRexBlockForProgram(NSString *program, NSDictionary<NSString *, NSString *> *environment);

// 选中分屏，返回它当前所属的会话 ID；分屏已关闭、命令不可用或超时返回 nil。shown 表示 App（进程号 app）已经切到
// 它所在的标签页，这要求用户在 Rex 里打开 Remote Control。会阻塞，不要在主线程调用。
NSString *CCPetsRexSelectBlock(NSString *executable, NSString *block, pid_t app, BOOL *shown);

// Rex 的 Remote Control 开关，默认关闭。只用于提示，不代用户修改。
BOOL CCPetsRexRemoteControlEnabled(void);

// YES 表示 Rex 正在运行且已接手：后台选中分屏，再切到所属会话；无论是否选中，最后都由 activate 前置应用。
// 目标不带分屏时返回 NO。
BOOL CCPetsRequestRexFocus(NSDictionary *target, void (^activate)(void));
