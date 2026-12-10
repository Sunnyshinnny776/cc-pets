#import "CCPetsRemoteService.h"
#import "CCPetsBridge.h"
#import "CCPetsBridgeSlack.h"
#import "CCPetsBridgeStore.h"
#import "CCPetsCLISupport.h"
#import "CCPetsL10n.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/file.h>
#import <errno.h>
#import <fcntl.h>
#import <unistd.h>

#ifdef CC_PETS_REMOTE_DEV_PUBLIC_KEY
static NSString *CurrentCodeHash(void) {
    SecCodeRef selfCode = NULL;
    CFDictionaryRef info = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &selfCode) != errSecSuccess) return nil;
    OSStatus status = SecCodeCopySigningInformation(selfCode, kSecCSSigningInformation, &info);
    CFRelease(selfCode);
    if (status != errSecSuccess) return nil;
    NSDictionary *signing = CFBridgingRelease(info);
    NSData *hash = signing[(__bridge id)kSecCodeInfoUnique];
    if (hash.length != 20) return nil;
    NSMutableString *hex = [NSMutableString stringWithCapacity:40];
    const unsigned char *bytes = hash.bytes;
    for (NSUInteger i = 0; i < hash.length; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}
#endif

static NSString *HelperPath(void) {
#ifdef CC_PETS_REMOTE_RELEASE_HASH
    NSString *directory = CCPetsExecutablePath().stringByDeletingLastPathComponent;
    BOOL bundled = [directory.lastPathComponent isEqual:@"MacOS"] &&
        [directory.stringByDeletingLastPathComponent.lastPathComponent isEqual:@"Contents"];
    NSString *contents = bundled ? directory.stringByDeletingLastPathComponent :
        [directory stringByAppendingPathComponent:@"CC Pets.app/Contents"];
    NSString *path = [contents stringByAppendingPathComponent:@"Helpers/cc-pets-remote"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length || data.length > UINT32_MAX) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof(digest); i++) [hex appendFormat:@"%02x", digest[i]];
    return [hex isEqual:@CC_PETS_REMOTE_RELEASE_HASH] ? path : nil;
#elif defined(CC_PETS_REMOTE_DEV_PUBLIC_KEY)
    NSString *hash = CurrentCodeHash();
    if (!hash) return nil;
    NSString *directory = CCPetsExecutablePath().stringByDeletingLastPathComponent;
    if ([directory.lastPathComponent isEqual:@"MacOS"] && [directory.stringByDeletingLastPathComponent.lastPathComponent isEqual:@"Contents"])
        directory = directory.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSString *pair = [[directory stringByAppendingPathComponent:@".cc-pets-remote"] stringByAppendingPathComponent:hash];
    return CCPetsRealPath([pair stringByAppendingPathComponent:@"current/cc-pets-remote"]);
#elif defined(CC_PETS_REMOTE_DEV_HELPER)
    return @CC_PETS_REMOTE_DEV_HELPER;
#else
    return nil;
#endif
}

BOOL CCBridgeSlackAdapterRunning(void) {
    // The foreground and managed paths share the store's exclusive lock.
    NSString *guard = [CCBridgeStateDirectory() stringByAppendingPathComponent:@"locks/slack-adapter.pid.lock"];
    int fd = open(guard.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NO;
    BOOL held = flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK;
    close(fd);
    return held;
}

NSString *CCBridgeSlackConnectionDescription(void) {
    id raw = CCBridgeReadJSON([CCBridgeStateDirectory() stringByAppendingPathComponent:@"slack-status.json"]);
    NSDictionary *record = [raw isKindOfClass:NSDictionary.class] ? raw : nil;
    BOOL running = CCBridgeSlackAdapterRunning();
    if ([record[@"state"] isEqual:@"error"]) return record[@"detail"];
    if (!running) return L(@"Waiting to connect");
    NSString *owner = [NSString stringWithContentsOfFile:[CCBridgeStateDirectory() stringByAppendingPathComponent:@"locks/slack-adapter.pid"]
        encoding:NSUTF8StringEncoding error:nil];
    if (owner.intValue == [record[@"pid"] intValue]) {
        if ([record[@"state"] isEqual:@"connected"]) return [record[@"detail"] length] ? record[@"detail"] : L(@"Connected");
        if ([record[@"state"] isEqual:@"reconnecting"]) return L(@"Reconnecting…");
    }
    return L(@"Connecting…");
}

static NSString *ChildRequirement(NSURL *executable) {
#ifdef CC_PETS_REMOTE_CHILD_REQUIREMENT
    return @CC_PETS_REMOTE_CHILD_REQUIREMENT;
#elif defined(CC_PETS_REMOTE_DEV_PUBLIC_KEY)
    // The development host must be signed before its helper can pin its hash.
    // Authenticate the resulting helper pin with the checkout's build key.
    NSURL *base = executable.URLByDeletingLastPathComponent;
    NSData *pin = [NSData dataWithContentsOfURL:[base URLByAppendingPathComponent:@"cdhash"]];
    NSData *signature = [NSData dataWithContentsOfURL:[base URLByAppendingPathComponent:@"cdhash.sig"]];
    if (pin.length != 40 || !signature.length) return nil;
    NSData *publicKey = [[NSData alloc] initWithBase64EncodedString:@CC_PETS_REMOTE_DEV_PUBLIC_KEY options:0];
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
                                 (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPublic};
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)publicKey, (__bridge CFDictionaryRef)attributes, NULL);
    if (!key) return nil;
    BOOL valid = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
        (__bridge CFDataRef)pin, (__bridge CFDataRef)signature, NULL);
    CFRelease(key);
    if (!valid) return nil;
    NSString *hex = [[NSString alloc] initWithData:pin encoding:NSASCIIStringEncoding];
    return [NSString stringWithFormat:@"cdhash H\"%@\"", hex];
#else
    return nil;
#endif
}

// The path may have been replaced after launch preparation. Check the live
// process while it is blocked on its private input pipe.
static BOOL ExpectedChild(NSTask *task, NSString *expected) {
    if (!expected) return NO;
    SecCodeRef child = NULL;
    SecRequirementRef requirement = NULL;
    NSDictionary *attrs = @{(__bridge id)kSecGuestAttributePid: @(task.processIdentifier)};
    OSStatus status = SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attrs, kSecCSDefaultFlags, &child);
    if (!status) status = SecRequirementCreateWithString((__bridge CFStringRef)expected, kSecCSDefaultFlags, &requirement);
    if (!status) status = SecCodeCheckValidity(child, kSecCSDefaultFlags, requirement);
    if (requirement) CFRelease(requirement);
    if (child) CFRelease(child);
    return status == errSecSuccess;
}

static BOOL LaunchWithPrivateInput(NSTask *task, NSPipe *pipe) {
    NSString *expected = ChildRequirement(task.executableURL);
    if (!expected || fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) < 0) return NO;
    task.standardInput = pipe;
    if (![task launchAndReturnError:nil]) return NO;
    if (ExpectedChild(task, expected)) return YES;
    [pipe.fileHandleForWriting closeAndReturnError:nil];
    if (task.running) [task terminate];
    return NO;
}

static NSDictionary *ReadReply(FILE *stream) {
    char *line = NULL;
    size_t capacity = 0;
    ssize_t length = getline(&line, &capacity, stream);
    NSData *data = length > 0 ? [NSData dataWithBytes:line length:(NSUInteger)length] : nil;
    free(line);
    id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

@implementation CCPetsRemoteService

+ (NSTask *)task:(NSArray<NSString *> *)arguments {
    NSString *path = HelperPath();
    if (!path || ![NSFileManager.defaultManager isExecutableFileAtPath:path]) return nil;
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
    [environment removeObjectsForKeys:@[@"SLACK_APP_TOKEN", @"SLACK_BOT_TOKEN"]];
    environment[@"CC_PETS_LANGUAGE"] = CCPetsCurrentLanguage();
    if (!environment[@"CC_PETS_LOCALIZATION_DIR"]) {
        NSString *bundle = NSBundle.mainBundle.bundlePath;
        environment[@"CC_PETS_LOCALIZATION_DIR"] = [bundle.pathExtension isEqual:@"app"]
            ? NSBundle.mainBundle.resourcePath : CCPetsExecutablePath().stringByDeletingLastPathComponent;
    }
    task.environment = environment;
    return task;
}

+ (NSTask *)adapterTaskForProvider:(NSString *)provider arguments:(NSArray<NSString *> *)arguments {
    return [self task:[@[provider, @"connect"] arrayByAddingObjectsFromArray:arguments]];
}

+ (NSDictionary *)requestForProvider:(NSString *)provider payload:(NSDictionary *)request confirmSave:(BOOL (^)(void))confirmSave {
    NSDictionary *failed = @{@"error": L(@"The remote connection helper is unavailable. Reinstall CC Pets and try again.")};
    NSMutableData *input = [[NSJSONSerialization dataWithJSONObject:request options:0 error:nil] mutableCopy];
    NSTask *task = [self task:@[provider, @"configure"]];
    if (!task || !input) return failed;
    [input appendBytes:"\n" length:1];
    NSPipe *inPipe = [NSPipe pipe], *outPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    if (!LaunchWithPrivateInput(task, inPipe)) return failed;
    FILE *stream = fdopen(dup(outPipe.fileHandleForReading.fileDescriptor), "r");
    NSDictionary *reply = nil;
    if (stream && [inPipe.fileHandleForWriting writeData:input error:nil]) {
        reply = ReadReply(stream);
        if ([reply[@"ready"] isEqual:@YES]) {
            NSData *decision = [(confirmSave && confirmSave() ? @"save\n" : @"cancel\n") dataUsingEncoding:NSUTF8StringEncoding];
            reply = [inPipe.fileHandleForWriting writeData:decision error:nil] ? ReadReply(stream) : nil;
        }
    }
    [inPipe.fileHandleForWriting closeAndReturnError:nil];
    if (stream) fclose(stream);
    [task waitUntilExit];
    if (task.terminationStatus == 0 && ([reply[@"ok"] isEqual:@YES] ||
        [reply[@"cancelled"] isEqual:@YES] || [reply[@"fields"] isKindOfClass:NSDictionary.class] ||
        [reply[@"error"] isKindOfClass:NSString.class])) return reply;
    return failed;
}
@end

int CCBridgeStartSlackClient(NSArray<NSString *> *arguments) {
    NSMutableDictionary *overrides = [NSMutableDictionary dictionary];
    if (![arguments.firstObject isEqual:@"--managed"]) {
        overrides[@"app"] = CCPetsEnvironmentValue(@"SLACK_APP_TOKEN");
        overrides[@"bot"] = CCPetsEnvironmentValue(@"SLACK_BOT_TOKEN");
    }
    NSTask *task = [CCPetsRemoteService adapterTaskForProvider:@"slack" arguments:arguments];
    BOOL started;
    if (overrides.count && task) {
        task.arguments = [@[@"slack", @"connect-with-overrides"] arrayByAddingObjectsFromArray:arguments];
        NSPipe *pipe = [NSPipe pipe];
        started = LaunchWithPrivateInput(task, pipe);
        if (started) {
            NSMutableData *data = [[NSJSONSerialization dataWithJSONObject:overrides options:0 error:nil] mutableCopy];
            [data appendBytes:"\n" length:1];
            started = data && [pipe.fileHandleForWriting writeData:data error:nil];
            [pipe.fileHandleForWriting closeAndReturnError:nil];
        }
    } else {
        started = [task launchAndReturnError:nil];
    }
    if (!started) {
        CCPetsPrintLine(stderr, L(@"The remote connection helper is unavailable. Reinstall CC Pets and try again."));
        return 1;
    }
    [task waitUntilExit];
    return task.terminationReason == NSTaskTerminationReasonExit ? task.terminationStatus : 128 + task.terminationStatus;
}
