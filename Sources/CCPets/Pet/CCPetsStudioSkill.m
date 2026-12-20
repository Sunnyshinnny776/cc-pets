#import "CCPetsStudioSkill.h"
#import "CCPetsVersion.h"
#import "CCPetsL10n.h"
#import <CommonCrypto/CommonDigest.h>
#import <stdio.h>
#import <errno.h>

static NSString *const StudioName = @"cc-pets-studio";
static NSString *const Receipt = @".cc-pets-install.json";

static BOOL Fail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"CCPetsStudio" code:1
        userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

static NSString *FileType(NSString *path) {
    return [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileType;
}

// Keep an inventory in the receipt. Unknown files (including dotfiles) count as edits.
// Never follow a symbolic link when inspecting the installed tree.
static NSDictionary *Inventory(NSString *root) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![FileType(root) isEqual:NSFileTypeDirectory]) return nil;
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:@""];
    while (pending.count) {
        NSString *parent = pending.lastObject;
        [pending removeLastObject];
        NSArray *children = [fm contentsOfDirectoryAtPath:[root stringByAppendingPathComponent:parent] error:NULL];
        if (!children) return nil;
        for (NSString *child in children) {
            NSString *name = parent.length ? [parent stringByAppendingPathComponent:child] : child;
            if ([name isEqual:Receipt]) continue;
            NSString *path = [root stringByAppendingPathComponent:name];
            NSDictionary *info = [fm attributesOfItemAtPath:path error:NULL];
            if (files.count >= 128) return nil;
            if ([info.fileType isEqual:NSFileTypeDirectory]) {
                files[name] = @"directory";
                [pending addObject:name];
                continue;
            }
            if (![info.fileType isEqual:NSFileTypeRegular] || info.fileSize > 1024*1024) return nil;
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (!data) return nil;
            unsigned char hash[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
            files[name] = [[NSData dataWithBytes:hash length:sizeof(hash)] base64EncodedStringWithOptions:0];
        }
    }
    return files;
}

static BOOL MoveExclusive(NSString *from, NSString *to, NSError **error) {
    if (renamex_np(from.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0) return YES;
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    return NO;
}

@implementation CCPetsStudioSkill {
    NSString *_source;
    NSString *_backupRoot;
    NSDictionary *_bundledFiles;
}

- (instancetype)initWithSource:(NSString *)source home:(NSString *)home client:(NSString *)client {
    NSDictionary *paths = @{@"codex": @".agents/skills", @"claude": @".claude/skills",
                            @"agy": @".gemini/antigravity-cli/skills"};
    if (!home.isAbsolutePath || !source.isAbsolutePath || !paths[client]) return nil;
    if ((self = [super init])) {
        _client = client.copy;
        _source = source.copy;
        _directory = [[home stringByAppendingPathComponent:paths[client]] stringByAppendingPathComponent:StudioName];
        _backupRoot = [home stringByAppendingPathComponent:@".cc-pets/skill-backups"];
        _bundledFiles = Inventory(source);
        NSString *version = [[NSString stringWithContentsOfFile:[source stringByAppendingPathComponent:@"VERSION"]
            encoding:NSUTF8StringEncoding error:NULL] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        BOOL valid = NO;
        CompareStableVersions(version, version, &valid);
        if (valid && _bundledFiles[@"SKILL.md"] &&
            _bundledFiles[@"references/gestures.md"] && _bundledFiles[@"references/hd-clips.md"] &&
            _bundledFiles[@"agents/openai.yaml"]) _bundledVersion = version;
        [self refresh];
    }
    return self;
}

- (void)refresh {
    _installedVersion = nil;
    NSString *type = FileType(_directory);
    _state = type ? CCPetsStudioUnmanaged : CCPetsStudioAbsent;
    if (![type isEqual:NSFileTypeDirectory]) return;
    NSString *path = [_directory stringByAppendingPathComponent:Receipt];
    if (![FileType(path) isEqual:NSFileTypeRegular] ||
        [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileSize > 65536) return;
    NSData *data = [NSData dataWithContentsOfFile:path];
    id record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![record isKindOfClass:NSDictionary.class] || ![record[@"owner"] isEqual:@"cc-pets"] ||
        ![record[@"client"] isEqual:_client] || ![record[@"files"] isKindOfClass:NSDictionary.class] ||
        ![record[@"version"] isKindOfClass:NSString.class]) return;
    BOOL valid = NO;
    NSComparisonResult order = CompareStableVersions(record[@"version"], _bundledVersion ?: @"0.0.0", &valid);
    if (!valid) return;
    _installedVersion = record[@"version"];
    NSDictionary *files = Inventory(_directory);
    // The beta restarted versioning at 1.0.0. Only pre-reset receipts used these
    // higher numbers without a version epoch. Keep protecting newer releases.
    BOOL previousBeta = !record[@"versionEpoch"] && [@[@"1.1.0", @"1.2.0"] containsObject:_installedVersion];
    if (![files isEqual:record[@"files"]]) _state = CCPetsStudioModified;
    else if (order == NSOrderedDescending && !previousBeta) _state = CCPetsStudioNewer;
    else if (order == NSOrderedAscending || ![files isEqual:_bundledFiles]) _state = CCPetsStudioOutdated;
    else _state = CCPetsStudioCurrent;
}

- (BOOL)changeInstalling:(BOOL)install approved:(BOOL)approved error:(NSError **)error {
    CCPetsStudioState previous = _state;
    [self refresh];
    _backupPath = nil;
    if (_state != previous || _state == CCPetsStudioUnmanaged ||
        (_state == CCPetsStudioModified && !approved) ||
        (install && (!_bundledVersion || _state == CCPetsStudioNewer)))
        return Fail(error, L(@"Check the skill status and try again."));
    if ((install && _state == CCPetsStudioCurrent) || (!install && _state == CCPetsStudioAbsent)) return YES;

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *parent = _directory.stringByDeletingLastPathComponent;
    if (![fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSString *stage = [parent stringByAppendingPathComponent:[@".studio-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *previousPath = nil;
    BOOL keepBackup = _state == CCPetsStudioModified;
    if (keepBackup) {
        NSString *folder = [_backupRoot stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if (![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        previousPath = [folder stringByAppendingPathComponent:StudioName];
    } else if (_state != CCPetsStudioAbsent) {
        previousPath = [stage stringByAppendingString:@"-previous"];
    }
    if (install) {
        if (![fm copyItemAtPath:_source toPath:stage error:error]) return NO;
        NSDictionary *receipt = @{@"owner": @"cc-pets", @"client": _client,
            @"version": _bundledVersion, @"versionEpoch": @1, @"files": _bundledFiles};
        NSData *data = [NSJSONSerialization dataWithJSONObject:receipt options:0 error:error];
        if (![Inventory(stage) isEqual:_bundledFiles] || !data ||
            ![data writeToFile:[stage stringByAppendingPathComponent:Receipt]
                       options:NSDataWritingWithoutOverwriting error:error]) {
            [fm removeItemAtPath:stage error:NULL];
            if (error && !*error) Fail(error, L(@"The bundled skill could not be verified."));
            return NO;
        }
    }
    if (previousPath && !MoveExclusive(_directory, previousPath, error)) {
        if (install) [fm removeItemAtPath:stage error:NULL];
        return NO;
    }
    if (install && !MoveExclusive(stage, _directory, error)) {
        if (previousPath && !MoveExclusive(previousPath, _directory, NULL)) _backupPath = previousPath;
        [fm removeItemAtPath:stage error:NULL];
        return NO;
    }
    if (keepBackup) _backupPath = previousPath;
    else if (previousPath && ![fm removeItemAtPath:previousPath error:error]) {
        _backupPath = previousPath;
        return NO;
    }
    [self refresh];
    return YES;
}

- (BOOL)installBackingUpChanges:(BOOL)approved error:(NSError **)error {
    return [self changeInstalling:YES approved:approved error:error];
}
- (BOOL)uninstallBackingUpChanges:(BOOL)approved error:(NSError **)error {
    return [self changeInstalling:NO approved:approved error:error];
}
@end
