#import <Foundation/Foundation.h>

// Sidecar 唤醒空闲对话时发的那一行输入；hook 据此认出这一轮是被唤醒的。
BOOL CCBridgeIsAntigravityAppWakePrompt(id input);
int CCBridgeRunAntigravityAppSidecar(void);
