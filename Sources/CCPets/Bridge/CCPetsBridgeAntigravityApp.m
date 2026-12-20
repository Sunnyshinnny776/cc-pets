#import "CCPetsBridgeAntigravityApp.h"
#import "CCPetsL10n.h"
#import "CCPetsBridgeCore.h"
#import "CCPetsBridge.h"
#import "CCPetsBridgeStore.h"
#import "CCPetsCLISupport.h"
#import <signal.h>
#import <stdio.h>
#import <unistd.h>

#define LF(localized, values) CCPetsInterpolate(localized, values)

// 升级前的 Sidecar 发的是这句固定英文，升级过程中仍可能出现，照样认作唤醒。
static NSString *const LegacyWakePrompt = @"[cc-bridge inbox] A teammate message is waiting in the local CC Bridge inbox. Read the message context supplied by the hook and handle it within this session’s permissions. If there is no supplied message, stop without taking any action.";

// 只认 Bridge 自己的唤醒语。前缀不分语言：Sidecar 与 hook 可能在不同语言环境下运行。
BOOL CCBridgeIsAntigravityAppWakePrompt(id input) {
    if (![input isKindOfClass:NSString.class]) return NO;
    return [input hasPrefix:CCBridgeNoticePrefix()] || [input hasPrefix:@"cc-bridge · "] || [input isEqual:LegacyWakePrompt];
}

static volatile sig_atomic_t SidecarStopping;

static void StopSidecar(int signalNumber) {
    (void)signalNumber;
    SidecarStopping = 1;
}

static BOOL WakeEnabled(void) {
    NSDictionary *options = CCBridgeOptions();
    return [options[@"antigravityApp"] boolValue] && [options[@"wake"] boolValue];
}

static BOOL IsHostedConversation(NSDictionary *session, NSNumber *hostPID) {
    return [session[@"provider"] isEqual:CCBridgeAntigravityAppProvider] &&
        [CCBridgeSessionHostPID(session) isEqual:hostPID] && ![session[@"status"] isEqual:@"gone"];
}

// Reserve the head under the inbox lock; later arrivals cannot change which body a wake selects.
static void WakeIdleConversations(NSString *agentAPI, NSNumber *hostPID,
    NSMutableDictionary<NSString *, NSDictionary *> *attempts) {
    NSMutableSet<NSString *> *active = [NSMutableSet set];
    for (NSDictionary *session in CCBridgeListSessions()) {
        if (SidecarStopping) return;
        if (!IsHostedConversation(session, hostPID)) continue;
        NSString *sessionID = CCBridgeSafeSessionId(session[@"session"]);
        if (!sessionID || ![[NSUUID alloc] initWithUUIDString:sessionID]) continue;

        if (!CCBridgePendingCount(sessionID)) continue;
        [active addObject:sessionID];
        if (![session[@"status"] isEqual:@"idle"]) continue;
        NSDictionary *previous = attempts[sessionID];
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now < [previous[@"retryAt"] doubleValue]) continue;
        NSDictionary *head = CCBridgeReserveWakeHead(sessionID, 15, CCBridgeNoticeLine);
        if (!head) continue;
        NSString *mid = head[@"id"];
        NSDictionary *target = CCBridgeReadSession(sessionID);
        if (!IsHostedConversation(target, hostPID) || ![target[@"status"] isEqual:@"idle"] ||
            SidecarStopping || !WakeEnabled()) {
            CCBridgeUpdateReceipt(mid, @{@"noticeUntil": @0});
            continue;
        }
        int status = CCPetsRun(agentAPI, @[@"send-message", sessionID, head[@"wakeLine"]], nil, nil, 5, nil, nil);
        if (status == 0 || status == CCPetsRunTimedOut) {
            CCBridgeUpdateReceipt(mid, @{@"noticeAccepted": @(status == 0), @"noticeUntil": @(CCPetsMilliseconds() + 60000)});
            [attempts removeObjectForKey:sessionID];
        } else {
            CCBridgeUpdateReceipt(mid, @{@"noticeUntil": @0});
            double delay = [previous[@"id"] isEqual:mid] ? MIN(60, 2 * [previous[@"delay"] doubleValue]) : 2;
            attempts[sessionID] = @{@"id": mid, @"delay": @(delay), @"retryAt": @(now + delay)};
        }
    }
    for (NSString *sessionID in attempts.allKeys) {
        if (![active containsObject:sessionID]) [attempts removeObjectForKey:sessionID];
    }
}

int CCBridgeRunAntigravityAppSidecar(void) {
    pid_t parent = getppid();
    NSDictionary *ancestor = CCBridgeFindAgentAncestor(parent);
    NSNumber *hostPID = ancestor[@"pid"];
    NSString *dataDirectory = CCPetsEnvironmentValue(@"ANTIGRAVITY_EXECUTABLE_DATA_DIR");
    NSString *agentAPI = CCPetsFindRealExecutable(@"agentapi", nil);
    if (![ancestor[@"provider"] isEqual:CCBridgeAntigravityAppProvider] || hostPID.intValue <= 1 ||
        !dataDirectory.isAbsolutePath || !agentAPI.isAbsolutePath) {
        fputs("cc-pets: agy-app-sidecar requires an Antigravity App-managed Sidecar and agentapi.\n", stderr);
        return 0;
    }

    NSString *lock = nil;
    struct sigaction action = {0};
    struct sigaction previousInterrupt = {0}, previousTerminate = {0}, previousHangup = {0};
    action.sa_handler = StopSidecar;
    sigemptyset(&action.sa_mask);
    SidecarStopping = 0;
    sigaction(SIGINT, &action, &previousInterrupt);
    sigaction(SIGTERM, &action, &previousTerminate);
    sigaction(SIGHUP, &action, &previousHangup);
    @try {
        NSString *lockName = [NSString stringWithFormat:@"agy-app-sidecar-%@", hostPID];
        NSMutableDictionary<NSString *, NSDictionary *> *attempts = [NSMutableDictionary dictionary];
        while (!SidecarStopping && getppid() == parent && CCBridgeProcessAlive(hostPID.intValue)) {
            @autoreleasepool {
                if (WakeEnabled()) {
                    if (!lock) lock = CCBridgeAcquireLock(lockName);
                    if (lock) WakeIdleConversations(agentAPI, hostPID, attempts);
                }
            }
            if (!SidecarStopping) sleep(1);
        }
        return 0;
    } @catch (NSException *exception) {
        fputs("cc-pets: Antigravity App Sidecar could not access the CC Bridge state.\n", stderr);
        return 1;
    } @finally {
        CCBridgeReleaseLock(lock);
        sigaction(SIGINT, &previousInterrupt, NULL);
        sigaction(SIGTERM, &previousTerminate, NULL);
        sigaction(SIGHUP, &previousHangup, NULL);
    }
}
