#import <Foundation/Foundation.h>

// `cc-pets bridge <子命令>` 的入口。
//
// 面向用户：enable / configure / disable / status / list / send / name / inbox / agy
// 面向 CLI 集成（由 hooks / MCP 配置调用）：hook / watch / mcp / notify-idle
// 面向安装流程：refresh / teardown
//
// arguments 不含 "bridge" 本身。返回进程退出码。
int CCBridgeCommandMain(NSArray<NSString *> *arguments);
NSDictionary *CCBridgeHandleAntigravityHook(NSString *event, NSDictionary *payload);
void CCBridgeFinishAntigravityHook(BOOL written);
// Codex 的到信提醒由 bridge hook 决定是否开始新回合，桌宠事件也由它记录；桌宠自己的 hook 应跳过。
BOOL CCBridgeOwnsPromptEvent(NSDictionary *payload);
