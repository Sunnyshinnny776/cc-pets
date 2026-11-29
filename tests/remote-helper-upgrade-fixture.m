// Two differently built clients use a single helper. The test helper scopes
// real Security.framework operations to a disposable file keychain; it never
// sets an ACL, changes the default keychain, or contacts Slack.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "CCPetsRemoteService.h"
#import "CCPetsBridgeSlack.h"
#import "CCPetsL10n.h"

#ifdef TEST_CLIENT_VERSION
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        NSString *operation = @(argv[1]);
        if ([operation isEqual:@"unknown-provider"]) {
            NSTask *task = [CCPetsRemoteService adapterTaskForProvider:@"unsupported" arguments:@[]];
            if (![task launchAndReturnError:nil]) return 1;
            [task waitUntilExit];
            return task.terminationStatus;
        }
        if ([operation isEqual:@"foreground"]) return CCBridgeStartSlackClient(@[]);
        if ([operation isEqual:@"help"]) {
            CCPetsUseCommandLineLanguage(YES);
            return CCBridgeStartSlackClient(@[@"--help"]);
        }
        NSString *home = NSProcessInfo.processInfo.environment[@"CC_PETS_HOME"];
        NSData *file = [NSData dataWithContentsOfFile:[home stringByAppendingPathComponent:@"bridge-remote.json"]];
        NSDictionary *original = file ? [NSJSONSerialization JSONObjectWithData:file options:0 error:nil][@"slack"] : nil;
        NSMutableDictionary *request = [@{@"operation": @"test-save", @"app": @"", @"bot": @"",
            @"changes": original ?: @{@"enabled": @YES, @"discovery": @{@"name": @"test", @"channel": @"C123"}}} mutableCopy];
        if (original) request[@"original"] = original;
        BOOL denied = [operation isEqual:@"expect-denied"];
        if ([operation isEqual:@"create"] || [operation isEqual:@"cancel"]) {
            request[@"app"] = @"xapp-upgrade-fixture";
            request[@"bot"] = @"xoxb-upgrade-fixture";
        } else if ([operation isEqual:@"remove"]) {
            request[@"operation"] = @"remove";
            request[@"changes"] = @{@"enabled": @NO};
        } else if (!denied && ![operation isEqual:@"reuse"]) return 2;
        NSDictionary *reply = [CCPetsRemoteService requestForProvider:@"slack" payload:request confirmSave:^BOOL { return ![operation isEqual:@"cancel"]; }];
        if ([operation isEqual:@"cancel"]) return [reply[@"cancelled"] isEqual:@YES] ? 0 : 1;
        BOOL ok = denied ? [reply[@"fields"][@"bot_token"] isEqual:L(@"Unable to read the Slack token from Keychain. Click Test connection and save to retry.")] : [reply[@"ok"] isEqual:@YES];
        printf("Client %d, %s: %s\n", TEST_CLIENT_VERSION, argv[1], ok ? "pass" : "fail");
        return ok ? 0 : 1;
    }
}
#else
#import <dlfcn.h>
#import <objc/runtime.h>
#import "slack-probe-session.h"

static CFDictionaryRef Scoped(CFDictionaryRef query, BOOL add) {
    NSString *path = NSProcessInfo.processInfo.environment[@"CC_PETS_FIXTURE_KEYCHAIN"];
    NSCAssert([path.lastPathComponent isEqual:@"fixture.keychain-db"] &&
        ([path hasPrefix:@"/tmp/cc-pets-"] || [path hasPrefix:@"/private/tmp/cc-pets-"]), @"isolated keychain required");
    SecKeychainRef db = NULL;
    NSCAssert(SecKeychainOpen(path.fileSystemRepresentation, &db) == errSecSuccess, @"open test keychain");
    NSMutableDictionary *copy = [(__bridge NSDictionary *)query mutableCopy];
    if (add) copy[(__bridge id)kSecUseKeychain] = (__bridge id)db;
    else copy[(__bridge id)kSecMatchSearchList] = @[(__bridge id)db];
    CFRelease(db);
    return CFBridgingRetain(copy);
}

OSStatus SecItemAdd(CFDictionaryRef q, CFTypeRef *out) {
    CFDictionaryRef scoped = Scoped(q, YES);
    __typeof__(&SecItemAdd) add = dlsym(RTLD_NEXT, "SecItemAdd");
    OSStatus status = add(scoped, out);
    CFRelease(scoped);
    return status;
}
OSStatus SecItemCopyMatching(CFDictionaryRef q, CFTypeRef *out) {
    CFDictionaryRef scoped = Scoped(q, NO);
    __typeof__(&SecItemCopyMatching) read = dlsym(RTLD_NEXT, "SecItemCopyMatching");
    OSStatus status = read(scoped, out);
    CFRelease(scoped);
    return status;
}
OSStatus SecItemUpdate(CFDictionaryRef q, CFDictionaryRef changes) {
    CFDictionaryRef scoped = Scoped(q, NO);
    __typeof__(&SecItemUpdate) update = dlsym(RTLD_NEXT, "SecItemUpdate");
    OSStatus status = update(scoped, changes);
    CFRelease(scoped);
    return status;
}
OSStatus SecItemDelete(CFDictionaryRef q) {
    CFDictionaryRef scoped = Scoped(q, NO);
    __typeof__(&SecItemDelete) remove = dlsym(RTLD_NEXT, "SecItemDelete");
    OSStatus status = remove(scoped);
    CFRelease(scoped);
    return status;
}

@interface KeychainUpgradeProbe : SlackProbeSession
@end
@implementation KeychainUpgradeProbe
+ (void)load {
    NSCAssert(!getenv("SLACK_APP_TOKEN") && !getenv("SLACK_BOT_TOKEN"), @"helper inherited Slack credentials");
    SecKeychainSetUserInteractionAllowed(false);
    Method factory = class_getClassMethod(NSURLSession.class, @selector(sessionWithConfiguration:));
    method_setImplementation(factory, imp_implementationWithBlock(^id(id cls, NSURLSessionConfiguration *configuration) {
        return [KeychainUpgradeProbe new];
    }));
}
- (id)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))handler {
    NSString *mask = NSProcessInfo.processInfo.environment[@"CC_PETS_FIXTURE_OVERRIDES"];
    BOOL app = [request.URL.lastPathComponent isEqual:@"apps.connections.open"];
    NSString *expected = app ? @"Bearer xapp-upgrade-fixture" : @"Bearer xoxb-upgrade-fixture";
    if (app && [mask containsString:@"app"]) expected = @"Bearer xapp-foreground";
    if (!app && [mask containsString:@"bot"]) expected = @"Bearer xoxb-foreground";
    if (mask) self.failure = @"apps.connections.open"; // Stop after checking both bearer headers.
    NSCAssert([[request valueForHTTPHeaderField:@"Authorization"] isEqual:expected], @"expected the original stored token");
    return [super dataTaskWithRequest:request completionHandler:handler];
}
@end
#endif
