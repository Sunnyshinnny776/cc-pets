#import "CCPetsBridgeSlack.h"
#import <Security/Security.h>
#import <unistd.h>

// Release callers must be hardened and signed by the pinned publisher.
// Development helpers are separately built for the exact local app/CLI hashes.
static BOOL TrustedParent(pid_t parent) {
    SecCodeRef caller = NULL;
    SecRequirementRef requirement = NULL;
    NSDictionary *attrs = @{(__bridge id)kSecGuestAttributePid: @(parent)};
    OSStatus result = SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attrs, kSecCSDefaultFlags, &caller);
    if (!result) result = SecRequirementCreateWithString(CFSTR(CC_PETS_REMOTE_PARENT_REQUIREMENT), kSecCSDefaultFlags, &requirement);
    if (!result) result = SecCodeCheckValidity(caller, kSecCSDefaultFlags, requirement);
#ifdef CC_PETS_REMOTE_PUBLISHER
    CFDictionaryRef info = NULL;
    if (!result) result = SecCodeCopySigningInformation(caller, kSecCSSigningInformation, &info);
    NSDictionary *signing = (__bridge NSDictionary *)info;
    if (!result && !([signing[(__bridge id)kSecCodeInfoFlags] unsignedIntValue] & kSecCodeSignatureRuntime)) result = errSecAuthFailed;
    if (info) CFRelease(info);
#endif
    if (requirement) CFRelease(requirement);
    if (caller) CFRelease(caller);
    return result == errSecSuccess && getppid() == parent;
}

static NSDictionary *ReadRequest(void) {
    char *line = NULL;
    size_t capacity = 0;
    ssize_t length = getline(&line, &capacity, stdin);
    NSData *data = length > 0 ? [NSData dataWithBytes:line length:(NSUInteger)length] : nil;
    free(line);
    id request = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [request isKindOfClass:NSDictionary.class] ? request : nil;
}

static int RunSlack(pid_t parent, int argc, const char **argv) {
    if (argc == 2 && !strcmp(argv[1], "configure")) {
        NSDictionary *request = ReadRequest();
        if (!request) return 2;
        NSDictionary *reply = CCBridgeHandleSlackRequest(request, ^BOOL {
            if (fputs("{\"ready\":true}\n", stdout) < 0 || fflush(stdout) != 0) return NO;
            char confirmation[8];
            return fgets(confirmation, sizeof(confirmation), stdin) && !strcmp(confirmation, "save\n");
        });
        NSData *output = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
        return output && fwrite(output.bytes, 1, output.length, stdout) == output.length ? 0 : 1;
    }
    if (argc >= 2 && (!strcmp(argv[1], "connect") || !strcmp(argv[1], "connect-with-overrides"))) {
        dispatch_source_t lifetime = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, parent, DISPATCH_PROC_EXIT,
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        if (!lifetime) return 1;
        dispatch_source_set_event_handler(lifetime, ^{ _exit(0); });
        dispatch_resume(lifetime);
        if (getppid() != parent) return 1;
        NSMutableArray *args = [NSMutableArray array];
        for (int i = 2; i < argc; i++) [args addObject:@(argv[i])];
        @try {
            NSDictionary *overrides = nil;
            if (!strcmp(argv[1], "connect-with-overrides")) {
                overrides = ReadRequest();
                if (!overrides || ([args.firstObject isEqual:@"--managed"]) ||
                    (overrides[@"app"] && ![overrides[@"app"] isKindOfClass:NSString.class]) ||
                    (overrides[@"bot"] && ![overrides[@"bot"] isKindOfClass:NSString.class])) return 2;
            }
            return CCBridgeRunSlack(args, overrides);
        } @catch (NSException *exception) {
            fprintf(stderr, "%s\n", (exception.reason ?: exception.name).UTF8String);
            return 1;
        } @finally {
            dispatch_source_cancel(lifetime);
        }
    }
    return 2;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        pid_t parent = getppid();
        if (parent <= 1 || !TrustedParent(parent)) {
            fputs("Remote helper requires its CC Pets parent.\n", stderr);
            return 1;
        }
        if (argc >= 3 && !strcmp(argv[1], "slack")) return RunSlack(parent, argc - 1, argv + 1);
        fputs("Unknown remote provider or missing operation.\n", stderr);
        return 2;
    }
}
