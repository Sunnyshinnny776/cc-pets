#import "CCPetsStudioInternal.h"
#import "CCPetsStudioPublish.h"
#import "CCPetsCLISupport.h"
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>

const NSUInteger STSheetLimit = 64 * 1024 * 1024, STAssetLimit = 8 * 1024 * 1024;

NSDictionary *STBudgetReport(NSUInteger remaining) {
    NSUInteger used = CCPetsExtensionPixelBudget - remaining;
    return @{
        @"used" : @(used),
        @"remaining" : @(remaining),
        @"limit" : @(CCPetsExtensionPixelBudget),
        @"perStripLimit" : @(CCPetsStripPixelLimit),
        @"usedPercent" : @(round(used * 10000.0 / CCPetsExtensionPixelBudget) / 100.0),
        @"nearLimit" : used >= CCPetsExtensionPixelBudget * 9 / 10 ? @YES : @NO,
        @"exceedsLegacyLimit" : used > CCPetsLegacyPixelBudget ? @YES : @NO
    };
}

STImage *STDecodeExtension(NSData *data, NSUInteger *remaining) {
    STImage *strip = [STImage decode:data pngOnly:YES pixelLimit:MIN(*remaining, CCPetsStripPixelLimit)];
    *remaining -= strip.width * strip.height;
    return strip;
}

void STFail(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *reason = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    @throw [NSException exceptionWithName:@"CCPetsStudioError" reason:reason userInfo:nil];
}

void STRequire(BOOL condition, NSString *message) {
    if (!condition) STFail(@"%@", message);
}

NSString *STPath(NSString *dir, NSString *name) {
    return [dir stringByAppendingPathComponent:name];
}
NSString *STAbsolute(NSString *path) {
    return CCPetsResolvePath(path.stringByExpandingTildeInPath);
}
static NSString *Root(void) {
    return STAbsolute(STPath(CCPetsHomeDirectory(), @".cc-pets"));
}
static NSString *Pets(void) {
    return STPath(Root(), @"pets");
}
static NSString *Workspace(void) {
    return STPath(Root(), @"workspace");
}
static NSString *Type(NSString *path) {
    return [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileType;
}
BOOL STExists(NSString *path) {
    return Type(path) != nil;
}
BOOL STDirectoryExists(NSString *path) {
    return [Type(path) isEqual:NSFileTypeDirectory];
}

NSString *STName(NSString *name) {
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:@"/\\:"];
    STRequire(
        [name isKindOfClass:NSString.class] && name.length && ![name hasPrefix:@"."] &&
            [name isEqual:[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]] &&
            [name rangeOfCharacterFromSet:invalid].location == NSNotFound &&
            [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound,
        @"Expected a single visible pet name, not a path");
    return name;
}

NSString *STHash(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof digest; i++)
        [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

NSData *STRead(NSString *path, NSUInteger limit) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) STFail(@"Cannot open %@: %s", path, strerror(errno));
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || (uint64_t)st.st_size > limit) {
        close(fd);
        STFail(@"Expected a regular file of at most %lu bytes: %@", (unsigned long)limit, path);
    }
    NSMutableData *bytes = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
    NSUInteger offset = 0;
    while (offset < bytes.length) {
        ssize_t count = read(fd, (uint8_t *)bytes.mutableBytes + offset, bytes.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) {
            close(fd);
            STFail(@"Incomplete file: %@", path);
        }
        offset += count;
    }
    close(fd);
    return bytes;
}

NSData *STJSON(id object) {
    NSError *error = nil;
    NSData *result = [NSJSONSerialization dataWithJSONObject:object
                                                     options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys |
                                                             NSJSONWritingWithoutEscapingSlashes
                                                       error:&error];
    if (!result) STFail(@"%@", error.localizedDescription);
    return result;
}

id STReadJSON(NSString *path, Class type) {
    id obj = [NSJSONSerialization JSONObjectWithData:STRead(path, 16384) options:0 error:NULL];
    if (![obj isKindOfClass:type]) STFail(@"Invalid JSON: %@", path);
    return obj;
}
void STWrite(NSData *data, NSString *path) {
    NSError *error = nil;
    if (!data || ![data writeToFile:path options:NSDataWritingWithoutOverwriting error:&error])
        STFail(@"Cannot write %@: %@", path, error.localizedDescription);
}
void STDirectory(NSString *path) {
    NSError *error = nil;
    if (!STDirectoryExists(path) && ![NSFileManager.defaultManager createDirectoryAtPath:path
                                                             withIntermediateDirectories:YES
                                                                              attributes:@{
                                                                                  NSFilePosixPermissions : @0700
                                                                              }
                                                                                   error:&error])
        STFail(@"Cannot create %@: %@", path, error.localizedDescription);
}

static NSString *Temporary(NSString *dir, NSString *prefix) {
    NSString *candidate = STPath(dir, [prefix stringByAppendingString:@"XXXXXX"]);
    char *buffer = strdup(candidate.fileSystemRepresentation);
    if (!buffer || !mkdtemp(buffer)) {
        free(buffer);
        STFail(@"Cannot create workspace in %@", dir);
    }
    NSString *result = [NSFileManager.defaultManager stringWithFileSystemRepresentation:buffer
                                                                                 length:strlen(buffer)];
    free(buffer);
    return result;
}
static void NoLink(NSString *path) {
    if ([Type(path) isEqual:NSFileTypeSymbolicLink]) STFail(@"Refusing symbolic link: %@", path);
}
NSString *STWorkspace(NSString *name) {
    NSString *parent = STPath(Workspace(), STName(name));
    NoLink(Workspace());
    NoLink(parent);
    STDirectory(parent);
    NSDateFormatter *fmt = [NSDateFormatter new];
    fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    fmt.dateFormat = @"yyyyMMdd-HHmmss-";
    return Temporary(parent, [fmt stringFromDate:NSDate.date]);
}

NSString *STRun(NSString *output) {
    // Resolve existing ancestors first. Foundation treats /private/tmp aliases
    // differently for a new leaf and an existing one.
    NSString *root = Workspace();
    NoLink(root);
    NSString *message =
        @"Use 'cc-pets studio workspace NAME' first. Output must be inside ~/.cc-pets/workspace/NAME/RUN/";
    NSString *base = CCPetsRealPath(root);
    STRequire(base.length > 0, message);
    NSString *parent = output;
    NSMutableArray *missing = [NSMutableArray array];
    while (!STExists(parent) && parent.length > 1) {
        [missing insertObject:parent.lastPathComponent atIndex:0];
        parent = parent.stringByDeletingLastPathComponent;
    }
    NSString *resolved = CCPetsRealPath(parent);
    STRequire(resolved.length > 0, message);
    for (NSString *item in missing)
        resolved = STPath(resolved, item);
    NSString *prefix = [base stringByAppendingString:@"/"];
    STRequire([resolved hasPrefix:prefix], message);
    NSArray *parts = [[resolved substringFromIndex:prefix.length] pathComponents];
    STRequire(parts.count >= 3, message);
    NSString *run = STPath(STPath(base, parts[0]), parts[1]);
    STRequire(STDirectoryExists(run), message);
    return run;
}

NSString *STSourceName(NSString *source) {
    if (STDirectoryExists(source)) return source.lastPathComponent;
    NSString *parent = source.stringByDeletingLastPathComponent;
    if ([source.lastPathComponent.stringByDeletingPathExtension isEqual:@"spritesheet"] ||
        [parent.stringByDeletingLastPathComponent isEqual:Pets()])
        return parent.lastPathComponent;
    return source.lastPathComponent.stringByDeletingPathExtension;
}
NSString *STSourcePath(NSString *source) {
    if (!STDirectoryExists(source)) return source;
    NSString *manifest = STPath(source, @"pet.json");
    id configured = STExists(manifest) ? STReadJSON(manifest, NSDictionary.class)[@"spritesheetPath"] : nil;
    NSArray *names = @[ @"spritesheet.webp", @"spritesheet.png" ];
    if ([configured isKindOfClass:NSString.class] && [configured length])
        names = [@[ [configured lastPathComponent] ] arrayByAddingObjectsFromArray:names];
    for (NSString *file in names) {
        NSString *candidate = STPath(source, file);
        if ([Type(candidate) isEqual:NSFileTypeRegular]) return candidate;
    }
    STFail(@"No sprite sheet found in %@", source);
}

static NSData *Verified(NSString *dir, NSString *name, NSUInteger limit, NSDictionary *entry) {
    NSData *data = STRead(STPath(dir, name), limit);
    if (![entry isKindOfClass:NSDictionary.class] || ![STHash(data) isEqual:entry[@"sha256"]])
        STFail(@"Checksum mismatch: %@", name);
    return data;
}

NSDictionary *STRuntimeFiles(NSString *source, NSUInteger *remaining) {
    NSData *petData = STRead(STPath(source, @"pet.json"), 16384);
    NSData *configData = STRead(STPath(source, @"cc-pet.json"), 16384);
    NSDictionary *pet = [NSJSONSerialization JSONObjectWithData:petData options:0 error:NULL];
    NSDictionary *cfg = [NSJSONSerialization JSONObjectWithData:configData options:0 error:NULL];
    STRequire([pet isKindOfClass:NSDictionary.class] && [cfg isKindOfClass:NSDictionary.class],
              @"Invalid CC Pets package");
    NSString *sheet = pet[@"spritesheetPath"];
    STRequire(CCPetsIntegerInRange(cfg[@"version"], 1, 1) &&
                  [@[ @"spritesheet.webp", @"spritesheet.png" ] containsObject:sheet],
              @"Invalid CC Pets package");
    NSMutableDictionary *files =
        [@{@"pet.json" : petData, @"cc-pet.json" : configData, sheet : Verified(source, sheet, STSheetLimit, cfg)}
            mutableCopy];
    NSDictionary *clips = cfg[@"clips"] ?: @{};
    STRequire([clips isKindOfClass:NSDictionary.class], @"Invalid clip entries");
    NSUInteger left = CCPetsExtensionPixelBudget;
    for (NSString *key in clips) @autoreleasepool {
        STRequire(CCPetsValidActionName(key), @"Invalid clip entries");
        NSString *name = [key stringByAppendingPathExtension:@"png"];
        NSData *data = Verified(source, name, STAssetLimit, clips[key]);
        STImage *strip = STDecodeExtension(data, &left);
        NSArray *times = clips[key][@"durationsMs"];
        STRequire([times isKindOfClass:NSArray.class] && times.count && times.count <= 24, @"Invalid durations");
        for (id ms in times)
            STRequire(CCPetsIntegerInRange(ms, 40, 5000), @"Invalid frame duration");
        STSplitStrip(strip, times.count, name);
        files[name] = data;
    }
    if (cfg[@"idleLayers"]) {
        NSData *data = Verified(source, @"layers.png", STAssetLimit, cfg[@"idleLayers"]);
        STDecodeExtension(data, &left);
        files[@"layers.png"] = data;
    }
    if (remaining) *remaining = left;
    return files;
}

static void WriteFiles(NSDictionary *files, NSString *dir) {
    for (NSString *file in files)
        STWrite(files[file], STPath(dir, file));
}

NSDictionary *STInstall(NSString *source, NSString *name, NSString *mode) {
    NSString *run = STRun(source);
    STRequire([@[ @"add", @"replace" ] containsObject:mode], @"Choose add or replace");
    NSString *path = STPath(source, @"install-source.json");
    NSDictionary *origin = STExists(path) ? STReadJSON(path, NSDictionary.class) : nil;
    NSString *original = STName(origin ? origin[@"name"] : name);
    if (name && ![STName(name) isEqual:original])
        STFail(@"Original name does not match this package: %@", original);
    BOOL fresh = [origin[@"new"] isEqual:@YES];
    BOOL replace = [mode isEqual:@"replace"];
    STRequire(!(fresh && replace), @"New pets must be installed under an unused name");
    NSString *target = STPath(Pets(), replace || fresh ? original : [original stringByAppendingString:@"-HD"]);
    NoLink(Pets());
    NoLink(target);
    struct stat initial;
    if (replace) {
        if (lstat(target.fileSystemRepresentation, &initial) || !S_ISDIR(initial.st_mode))
            STFail(@"Original installed pet not found: %@", target);
        if (origin && ![STHash(STRead(STSourcePath(target), STSheetLimit)) isEqual:origin[@"sha256"]])
            STFail(@"Original sprite changed since build. Review it before replacing");
    } else if (STExists(target))
        STFail(@"Destination already exists: %@", target);
    NSUInteger remaining;
    NSDictionary *files = STRuntimeFiles(source, &remaining);
    STDirectory(Pets());
    NSString *stage = Temporary(Pets(), @".install-");
    NSString *backup = nil;
    @try {
        WriteFiles(files, stage);
        STSheet *sheet = [STSheet read:stage];
        NSDictionary *config = STReadJSON(STPath(stage, @"cc-pet.json"), NSDictionary.class);
        STRequire(CCPetsIntegerInRange(config[@"rows"], sheet.rows, sheet.rows), @"Package row count mismatch");
        if (replace) {
            struct stat current;
            if (lstat(target.fileSystemRepresentation, &current) || current.st_dev != initial.st_dev ||
                current.st_ino != initial.st_ino)
                STFail(@"Original directory changed during installation");
            backup = STPath(Temporary(run, @"backup-"), original);
        }
        NSError *error = nil;
        if (!CCPetsStudioPublish(stage, target, backup, &error)) {
            if (backup && STExists(backup)) STFail(@"Install failed. Original preserved at %@", backup);
            STFail(@"Cannot install package: %@", error.localizedDescription);
        }
    } @finally {
        if (STExists(stage)) [NSFileManager.defaultManager removeItemAtPath:stage error:NULL];
    }
    return @{
        @"mode" : mode,
        @"installed" : target,
        @"pixelBudget" : STBudgetReport(remaining),
        @"backup" : backup ?: NSNull.null,
        @"files" : [files.allKeys sortedArrayUsingSelector:@selector(compare:)]
    };
}
