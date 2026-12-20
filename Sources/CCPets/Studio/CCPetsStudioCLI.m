#import "CCPetsStudioCLI.h"
#import "CCPetsStudioInternal.h"
#import "CCPetsL10n.h"
#import <errno.h>
#import <stdio.h>

// Keep stdout machine-readable. Diagnostics and warnings go to stderr.
static void PrintHelp(void) {
    puts(L(@"Usage: cc-pets studio <command> [options]").UTF8String);
    puts("  workspace NAME\n"
         "  budget PACKAGE_DIR\n"
         "  inspect SOURCE OUTPUT.png [--references]\n"
         "  inspect SOURCE OUTPUT_DIR --export-layers\n"
         "  plan SOURCE OUTPUT --kind KIND [--actions NAME ...] [--features NAME ...] [--personality STYLE]\n"
         "  build SOURCE OUTPUT [--plan DIR] [--rows DIR] [--layers DIR] [--clips DIR] [--smooth]\n"
         "  extend SOURCE OUTPUT --clips DIR\n"
         "  repair SOURCE OUTPUT [--sheet FILE] [--clips DIR] [--layers DIR]\n"
         "  install PACKAGE [ORIGINAL_NAME] [--mode add|replace]\n"
         "  plan/build --new NAME OUTPUT [--directions]  (build requires --rows)\n"
         "\nKIND: creature | humanoid | machine | object | abstract\n"
         "STYLE: balanced | lively | aloof | lazy | shy | affectionate\n"
         "plan:  --actions replaces defaults. Use an empty list for no gestures.\n"
         "       --features rows standby resume layered gaze blink twitch swish spin sway pulse\n"
         "       Repeat a layer motion for each required part. Check with build --plan DIR.\n"
         "build: --kind KIND --personality STYLE --interval-scale 0.5..3\n"
         "       --motion none|hover|subtle|layered|breathe --idle-frame 0..5\n"
         "       --[no-]scan --[no-]track --[no-]emotes --[no-]rigid\n"
         "       --dark-fur-edges --blink CLOSED OPEN\n"
         "  cc-pets studio --version");
}

static NSNumber *Number(NSString *text, BOOL integer) {
    NSScanner *scanner = [NSScanner scannerWithString:text];
    scanner.charactersToBeSkipped = nil;
    double value;
    if (![scanner scanDouble:&value] || !scanner.isAtEnd || !isfinite(value) ||
        (integer && (value != floor(value) || value < 0 || value > 5)))
        STFail(@"Invalid numeric argument: %@", text);
    if (integer) return @((NSInteger)value);
    return @(value);
}

static NSDictionary *Parse(NSString *command, NSArray<NSString *> *args, NSMutableArray *positional) {
    NSDictionary *allowed = @{
        @"workspace" : @"",
        @"budget" : @"",
        @"install" : @"mode",
        @"inspect" : @"references export-layers",
        @"plan" : @"kind actions features personality new directions",
        @"build" :
            @"plan rows layers clips smooth dark-fur-edges blink idle-frame kind motion scan track emotes rigid new directions interval-scale personality",
        @"extend" : @"clips",
        @"repair" : @"clips sheet layers"
    };
    if (!allowed[command]) STFail(@"Unknown Studio command: %@", command);
    NSArray *keys = [allowed[command] componentsSeparatedByString:@" "];
    NSMutableDictionary *o = [NSMutableDictionary dictionary];
    BOOL options = YES;
    for (NSUInteger i = 0; i < args.count; i++) {
        NSString *arg = args[i];
        if (options && [arg isEqual:@"--"]) {
            options = NO;
            continue;
        }
        if (!options || ![arg hasPrefix:@"--"]) {
            [positional addObject:arg];
            continue;
        }
        NSString *key = [arg substringFromIndex:2];
        BOOL negative = [key hasPrefix:@"no-"];
        if (negative) key = [key substringFromIndex:3];
        BOOL toggle = [@[ @"scan", @"track", @"emotes", @"rigid" ] containsObject:key];
        if (!key.length || ![keys containsObject:key] || (negative && !toggle)) STFail(@"Unknown flag: %@", arg);
        if (o[key]) STFail(@"Repeated option: %@", arg);
        if (toggle ||
            [@[ @"references", @"export-layers", @"smooth", @"dark-fur-edges", @"new", @"directions" ] containsObject:key]) {
            o[key] = negative ? @NO : @YES;
        } else if ([key isEqual:@"actions"] || [key isEqual:@"features"]) {
            NSMutableArray *names = [NSMutableArray array];
            while (i + 1 < args.count && ![args[i + 1] hasPrefix:@"--"])
                [names addObject:args[++i]];
            o[key] = names;
        } else {
            if (++i >= args.count || [args[i] hasPrefix:@"--"]) STFail(@"Missing value for %@", arg);
            NSString *value = args[i];
            if ([key isEqual:@"blink"]) {
                if (++i >= args.count) STFail(@"Missing open frame");
                o[key] = @[ Number(value, YES), Number(args[i], YES) ];
            } else if ([key isEqual:@"idle-frame"] || [key isEqual:@"interval-scale"])
                o[key] = Number(value, [key isEqual:@"idle-frame"]);
            else if ([@[ @"sheet", @"rows", @"clips", @"layers", @"plan" ] containsObject:key])
                o[key] = STAbsolute(value);
            else
                o[key] = value;
        }
    }
    NSUInteger n = positional.count;
    BOOL single = [command isEqual:@"workspace"] || [command isEqual:@"budget"];
    if (single ? n != 1 : [command isEqual:@"install"] ? (n < 1 || n > 2) : n != 2)
        STFail(@"Invalid arguments for %@. See cc-pets studio --help", command);
    if ([command isEqual:@"plan"] && !o[@"kind"]) STFail(@"plan requires --kind");
    if (o[@"references"] && o[@"export-layers"]) STFail(@"Choose --references or --export-layers");
    if (o[@"kind"] &&
        ![@[ @"creature", @"humanoid", @"machine", @"object", @"abstract" ] containsObject:o[@"kind"]])
        STFail(@"Invalid --kind");
    if (o[@"motion"] && ![@[ @"none", @"hover", @"subtle", @"layered", @"breathe" ] containsObject:o[@"motion"]])
        STFail(@"Invalid --motion");
    if (o[@"interval-scale"] && !CCPetsNumberInRange(o[@"interval-scale"], 0.5, 3))
        STFail(@"Invalid interval scale");
    if (o[@"directions"] && !o[@"new"]) STFail(@"--directions only applies to new pets");
    if ([command isEqual:@"build"] && o[@"new"] && !o[@"rows"]) STFail(@"New pets require --rows");
    if (o[@"personality"])
        STRequire([@[ @"balanced", @"lively", @"aloof", @"lazy", @"shy", @"affectionate" ]
                      containsObject:o[@"personality"]],
                  @"Invalid personality");
    return o;
}

static NSDictionary *Run(NSString *command, NSArray *p, NSDictionary *o) {
    NSString *input = o[@"new"] ? STName(p[0]) : STAbsolute(p[0]);
    if ([command isEqual:@"budget"]) {
        NSUInteger remaining;
        STRuntimeFiles(input, &remaining);
        return @{@"pixelBudget" : STBudgetReport(remaining)};
    }
    if ([command isEqual:@"install"]) return STInstall(input, p.count == 2 ? p[1] : nil, o[@"mode"] ?: @"add");
    NSString *output = STAbsolute(p[1]);
    STRun(output);
    if (STExists(output)) STFail(@"Output already exists: %@", output);
    for (NSString *source in @[ input, o[@"clips"] ?: @"", o[@"layers"] ?: @"", o[@"rows"] ?: @"", o[@"plan"] ?: @"" ]) {
        if (source.isAbsolutePath && STDirectoryExists(source) &&
            [output.stringByResolvingSymlinksInPath
                hasPrefix:[source.stringByResolvingSymlinksInPath stringByAppendingString:@"/"]])
            STFail(@"Choose an output outside the source directories");
    }
    if ([command isEqual:@"inspect"] && !o[@"export-layers"]) {
        STSheet *sheet = [STSheet read:input];
        STDirectory(output.stringByDeletingLastPathComponent);
        STWrite(STContact(sheet, [o[@"references"] boolValue]).png, output);
        return @{
            @"rows" : @(sheet.rows),
            @"cell" : @[ @(sheet.width), @(sheet.height) ],
            @"contact" : output,
            @"idleWarnings" : STWarnings(sheet.idle)
        };
    }
    STDirectory(output.stringByDeletingLastPathComponent);
    NSString *tmp = STPath(output.stringByDeletingLastPathComponent,
                           [@".studio-" stringByAppendingString:NSUUID.UUID.UUIDString]);
    NSError *err = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:tmp
                                 withIntermediateDirectories:NO
                                                  attributes:@{
                                                      NSFilePosixPermissions : @0700
                                                  }
                                                       error:&err])
        STFail(@"%@", err.localizedDescription);
    @try {
        NSDictionary *result;
        if (o[@"export-layers"]) {
            NSUInteger count = STExportLayers(input, tmp);
            result = @{@"directory" : output, @"count" : @(count)};
        } else if ([command isEqual:@"plan"]) {
            STSheet *sheet = o[@"new"] ? nil : [STSheet read:input];
            result = STPlan(tmp, input, sheet, sheet ? sheet.rows : o[@"directions"] ? 11 : 9, o);
        } else {
            result = STPackage(tmp, input, command, o);
        }
        if (renamex_np(tmp.fileSystemRepresentation, output.fileSystemRepresentation, RENAME_EXCL))
            STFail(@"Cannot write %@: %s", output, strerror(errno));
        if (result[@"plan"] || result[@"package"]) {
            NSMutableDictionary *updated = result.mutableCopy;
            if (result[@"plan"])
                updated[@"plan"] = STPath(output, @"jobs.json");
            else
                updated[@"package"] = output;
            return updated;
        }
        return result;
    } @finally {
        if (STExists(tmp)) [NSFileManager.defaultManager removeItemAtPath:tmp error:NULL];
    }
}

int CCPetsStudioMain(NSArray<NSString *> *arguments) {
    if (!arguments.count || [arguments.firstObject isEqual:@"help"] || [arguments containsObject:@"--help"] ||
        [arguments containsObject:@"-h"]) {
        PrintHelp();
        return 0;
    }
    if ([arguments.firstObject isEqual:@"--version"]) {
        puts("cc-pets studio 1.0.0");
        return 0;
    }
    @try {
        NSString *command = arguments.firstObject;
        NSMutableArray *p = [NSMutableArray array];
        NSDictionary *opts = Parse(command, [arguments subarrayWithRange:NSMakeRange(1, arguments.count - 1)], p);
        if ([command isEqual:@"workspace"])
            puts(STWorkspace(p.firstObject).UTF8String);
        else {
            NSDictionary *result = Run(command, p, opts);
            NSDictionary *budget = result[@"pixelBudget"];
            if ([budget[@"nearLimit"] boolValue])
                fprintf(stderr, "Warning: extension pixel budget at %.2f%% (%lu pixels remaining).\n",
                        [budget[@"usedPercent"] doubleValue], [budget[@"remaining"] unsignedLongValue]);
            if ([budget[@"exceedsLegacyLimit"] boolValue])
                fprintf(stderr, "Warning: older clients with a %d-pixel budget may skip animations.\n",
                        CCPetsLegacyPixelBudget);
            NSData *output = STJSON(result);
            fwrite(output.bytes, 1, output.length, stdout);
            putchar('\n');
        }
        return 0;
    } @catch (NSException *exception) {
        fprintf(stderr, "cc-pets studio: %s\n", exception.reason.UTF8String);
        return 2;
    }
}
