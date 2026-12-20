#import "CCPetsStudioInternal.h"

static void CheckKeys(NSDictionary *dict, NSArray *allowed, NSString *label) {
    STRequire([dict isKindOfClass:NSDictionary.class], @"Expected a JSON object");
    for (NSString *key in dict)
        if (![allowed containsObject:key]) STFail(@"%@: unsupported field %@", label, key);
}

static NSDictionary *Behavior(NSDictionary *o, NSUInteger rows) {
    BOOL organic = STOrganic(o[@"kind"]);
    BOOL legacy = !o[@"kind"] && !o[@"layers"] && !o[@"idle-frame"];
    BOOL useDefaults = organic || legacy;
    BOOL band = o[@"layers"] && STExists(STPath(o[@"layers"], @"breathing.json"));
    NSString *motion = o[@"motion"] ?: (organic && band ? @"layered" : (useDefaults ? @"subtle" : @"none"));
    if ([o[@"track"] boolValue] && rows != 11) STFail(@"--track needs a v2 sheet with 16 directions");
    NSMutableDictionary *behavior = [NSMutableDictionary dictionary];
    for (NSString *key in
         @[ @"kind", @"layers", @"idle-frame", @"motion", @"track", @"scan", @"emotes", @"rigid" ]) {
        if (!o[key]) continue;
        behavior[@"motion"] = motion;
        NSNumber *enabled = useDefaults ? @YES : @NO;
        behavior[@"scan"] = o[@"scan"] ?: enabled;
        behavior[@"track"] = rows == 11 ? o[@"track"] ?: enabled : @NO;
        behavior[@"emotes"] = o[@"emotes"] ?: enabled;
        behavior[@"rigid"] = o[@"rigid"] ?: (useDefaults ? @NO : @YES);
        if (o[@"idle-frame"]) behavior[@"idleFrame"] = o[@"idle-frame"];
        break;
    }
    if (o[@"interval-scale"] || (o[@"personality"] && ![o[@"personality"] isEqual:@"balanced"]))
        behavior[@"intervalScale"] = o[@"interval-scale"] ?: STInterval(o[@"personality"]);
    return behavior;
}

// Export into the same format accepted by build/repair, keeping the original registration.
NSUInteger STExportLayers(NSString *source, NSString *output) {
    NSDictionary *files = STRuntimeFiles(source, NULL);
    NSDictionary *config = [NSJSONSerialization JSONObjectWithData:files[@"cc-pet.json"] options:0 error:NULL];
    NSDictionary *layers = config[@"idleLayers"];
    STRequire([layers isKindOfClass:NSDictionary.class], @"Source has no layered idle");
    NSArray *parts = CCPetsLayerParts(layers);
    STRequire(parts.count > 0, @"Invalid source layers");
    STImage *strip = [STImage decode:files[@"layers.png"] pngOnly:YES pixelLimit:CCPetsStripPixelLimit];
    NSArray<STImage *> *frames = STSplitStrip(strip, parts.count, @"layers.png");
    for (NSUInteger i = 0; i < frames.count; i++)
        STWrite(frames[i].png, STPath(output, [NSString stringWithFormat:@"%lu.png", (unsigned long)i]));
    STWrite(STJSON(parts), STPath(output, @"layers.json"));
    if ([config[@"behavior"][@"motion"] isEqual:@"layered"]) {
        NSDictionary *spec = config[@"behavior"][@"breathing"];
        STRequire(CCPetsValidBreathing(spec, parts, parts.count), @"Invalid source breathing");
        STWrite(STJSON(spec), STPath(output, @"breathing.json"));
    }
    return parts.count;
}

static NSArray *LoadLayers(NSString *dir, NSMutableDictionary *config, NSMutableDictionary *files,
                           NSUInteger *budget) {
    NSString *manifest = STPath(dir, @"layers.json");
    STRequire(STRead(manifest, 8192).length > 0, @"Empty layer manifest");
    NSArray *specs = STReadJSON(manifest, NSArray.class);
    STRequire(specs.count >= 1 && specs.count <= 8, @"Expected 1-8 layers ordered back to front");
    NSMutableArray *parts = [NSMutableArray array], *frames = [NSMutableArray array];
    for (NSDictionary *spec in specs) {
        STRequire([spec isKindOfClass:NSDictionary.class], @"Invalid layer spec");
        NSMutableArray *keys = [@[ @"motion", @"anchor" ] mutableCopy];
        NSString *motion = spec[@"motion"];
        if ([@[ @"spin", @"sway", @"pulse", @"swish" ] containsObject:motion]) [keys addObject:@"periodMs"];
        if ([motion isEqual:@"blink"]) [keys addObjectsFromArray:@[ @"pose", @"gaze" ]];
        if ([motion isEqual:@"pulse"]) [keys addObject:@"minOpacity"];
        if ([@[ @"sway", @"swish", @"twitch" ] containsObject:motion]) [keys addObject:@"degrees"];
        CheckKeys(spec, keys, @"layer");
        NSMutableDictionary *part = spec.mutableCopy;
        if (!part[@"anchor"]) part[@"anchor"] = @[ @0.5, @0.5 ];
        [parts addObject:part];
    }
    STRequire(CCPetsValidParts(parts), @"Invalid layer motion, anchor, periodMs, degrees, minOpacity, pose or gaze");
    for (NSUInteger i = 0; i < parts.count; i++)
        @autoreleasepool {
            NSString *file = [NSString stringWithFormat:@"%lu.png", (unsigned long)i];
            STImage *frame = [STImage decode:STRead(STPath(dir, file), STAssetLimit)
                                     pngOnly:YES
                                  pixelLimit:*budget];
            STImage *first = frames.firstObject;
            if ((first && (frame.width != first.width || frame.height != first.height)) ||
                fabs((double)frame.width / frame.height * 13 / 12 - 1) > 0.02 || !frame.hasVisibleAlpha)
                STFail(@"Layer %@: expected transparent PNGs with equal 12:13 canvases", file);
            *budget -= frame.width * frame.height;
            [frames addObject:frame];
        }
    NSData *strip = STPackLayers(frames).png;
    STRequire(strip.length <= STAssetLimit, @"layers.png exceeds 8 MiB");
    files[@"layers.png"] = strip;
    config[@"idleLayers"] = @{@"layout" : @"parts-v1", @"parts" : parts, @"sha256" : STHash(strip)};
    if ([config[@"behavior"][@"motion"] isEqual:@"layered"]) {
        NSString *path = STPath(dir, @"breathing.json");
        STRequire(STRead(path, 4096).length > 0, @"Missing breathing.json");
        NSDictionary *spec = STReadJSON(path, NSDictionary.class);
        CheckKeys(spec, @[ @"body", @"chest", @"followers" ], @"breathing");
        STRequire(CCPetsValidBreathing(spec, parts, parts.count),
                  @"Invalid breathing body, chest band or followers");
        for (NSDictionary *entry in spec[@"followers"]) {
            CheckKeys(entry, @[ @"layer", @"gain", @"delayMs" ], @"follower");
            if ([parts[[entry[@"layer"] unsignedIntegerValue]][@"motion"] isEqual:@"blink"])
                STRequire([entry[@"gain"] doubleValue] == 1 && ![entry[@"delayMs"] integerValue],
                          @"Blink layers follow the face automatically. Omit their follower or use gain 1 and delayMs 0");
        }
        config[@"behavior"][@"breathing"] = spec;
    }
    return STLayerPreview(frames, parts, [config[@"sampling"] isEqual:@"smooth"]);
}

static void ValidateAliases(NSDictionary *clips) {
    NSDictionary *aliases = @{@"standby" : @"sleep", @"resume" : @"wake", @"accent" : @"stretch"};
    for (NSString *name in aliases)
        if (clips[name] && clips[aliases[name]]) STFail(@"Use only one of %@ and %@", name, aliases[name]);
    if ((clips[@"resume"] || clips[@"wake"]) && !clips[@"sleep"] && !clips[@"standby"])
        STFail(@"resume/wake requires a standby/sleep clip");
}

// Keep only one copy of the source bytes per runtime file. Unrelated clips are never re-encoded.
static NSDictionary *LoadClips(NSString *dir, NSMutableDictionary *config, NSMutableDictionary *files,
                               NSString *personality, NSString *command, NSUInteger *remaining) {
    NSDictionary *specs = dir ? STReadJSON(STPath(dir, @"clips.json"), NSDictionary.class) : @{};
    if (dir && !specs.count) STFail(@"Invalid clip entries in clips.json");
    NSMutableDictionary *entries = [config[@"clips"] mutableCopy] ?: [NSMutableDictionary dictionary];
    for (NSString *name in specs) {
        STRequire(CCPetsValidActionName(name), @"Invalid clip entries in clips.json");
        if (entries[name] && [command isEqual:@"extend"])
            STFail(@"%@ already exists. Use repair to replace it", name);
        entries[name] = specs[name];
        [files removeObjectForKey:[name stringByAppendingPathExtension:@"png"]];
    }
    ValidateAliases(entries);
    // Count retained assets and the packed layer atlas once, after removing replaced clips.
    for (NSString *filename in files)
        @autoreleasepool {
            STDecodeExtension(files[filename], remaining);
        }
    NSMutableDictionary *poses = [NSMutableDictionary dictionary];
    for (NSString *name in specs) {
        id value = specs[name];
        NSDictionary *spec = [value isKindOfClass:NSDictionary.class] ? value : @{@"durationsMs" : value};
        BOOL state = STIsState(name);
        CheckKeys(spec, state ? @[ @"durationsMs" ] : @[ @"durationsMs", @"weight", @"cooldownSeconds" ], name);
        NSArray *times = spec[@"durationsMs"];
        STRequire([times isKindOfClass:NSArray.class] && times.count >= 1 && times.count <= 24,
                  @"Expected 1-24 durations");
        for (id ms in times)
            STRequire(CCPetsIntegerInRange(ms, 40, 5000), @"Expected durations of 40-5000 ms");
        NSString *file = [name stringByAppendingPathExtension:@"png"];
        NSData *data = STRead(STPath(dir, file), STAssetLimit);
        STImage *strip = STDecodeExtension(data, remaining);
        poses[name] = STSplitStrip(strip, times.count, name);
        NSMutableDictionary *entry = [@{@"sha256" : STHash(data), @"durationsMs" : times} mutableCopy];
        if (!state) [entry addEntriesFromDictionary:STActionSettings(name, spec, personality)];
        entries[name] = entry;
        files[file] = data;
    }
    if (entries.count) config[@"clips"] = entries;
    return poses;
}

NSDictionary *STPackage(NSString *out, NSString *input, NSString *command, NSDictionary *o) {
    BOOL fresh = [o[@"new"] boolValue], revision = ![command isEqual:@"build"];
    STSheet *original = fresh ? nil : [STSheet read:input];
    NSString *name = fresh ? input : STName(STSourceName(input));
    NSDictionary *origin = fresh
                               ? @{@"name" : name,
                                   @"new" : @YES}
                               : @{@"name" : name, @"sha256" : STHash(original.data)};
    NSUInteger rows = fresh ? (o[@"directions"] ? 11 : 9) : original.rows;
    STSheet *sheet = original;
    if (o[@"rows"]) sheet = [STSheet assemble:o[@"rows"] rows:rows];
    if (revision && !o[@"clips"] && !o[@"sheet"] && !o[@"layers"])
        STFail(@"Supply --clips, --sheet or --layers");
    if (o[@"sheet"]) {
        sheet = [STSheet read:o[@"sheet"]];
        STRequire(rows == sheet.rows && sheet.width == original.width && sheet.height == original.height,
                  @"Repair must preserve row count and cell size");
    }
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    NSMutableDictionary *config =
        [@{@"version" : @1,
           @"rows" : @(rows),
           @"sampling" : o[@"smooth"] ? @"smooth" : @"pixel"} mutableCopy];
    NSMutableDictionary *manifest = [@{@"spriteVersionNumber" : rows == 11 ? @2 : @1} mutableCopy];
    if (revision && STExists(STPath(input, @"cc-pet.json"))) {
        files = STRuntimeFiles(input, NULL).mutableCopy;
        manifest = [[NSJSONSerialization JSONObjectWithData:files[@"pet.json"] options:0 error:NULL] mutableCopy];
        config = [[NSJSONSerialization JSONObjectWithData:files[@"cc-pet.json"] options:0 error:NULL] mutableCopy];
        STRequire(CCPetsIntegerInRange(config[@"rows"], rows, rows), @"Package row count mismatch");
        if ([config[@"behavior"] isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *behavior = [config[@"behavior"] mutableCopy];
            for (NSString *key in @[ @"scan", @"track", @"emotes", @"rigid" ]) {
                NSNumber *flag = CCPetsBehaviorFlag(behavior[key]);
                if (flag) behavior[key] = flag;
            }
            config[@"behavior"] = behavior;
        }
        [files removeObjectsForKeys:@[ @"pet.json", @"cc-pet.json", manifest[@"spritesheetPath"] ]];
    }
    if (!revision) {
        if (o[@"rows"]) config[@"profile"] = @"work-v1";
        NSDictionary *behavior = Behavior(o, rows);
        if (behavior.count) config[@"behavior"] = behavior;
        if (o[@"dark-fur-edges"]) config[@"edgeTreatment"] = @"dark-fur";
        if ([behavior[@"motion"] isEqual:@"layered"] && !o[@"layers"])
            STFail(@"--motion layered requires --layers and breathing.json");
        if (o[@"blink"]) {
            NSNumber *closed = o[@"blink"][0], *opened = o[@"blink"][1];
            STRequire(![closed isEqual:opened] && ![sheet.idle[closed.unsignedIntegerValue].pixels
                                                      isEqual:sheet.idle[opened.unsignedIntegerValue].pixels],
                      @"Choose distinct closed and open poses");
            config[@"blink"] = @{@"closed" : closed, @"open" : opened};
        }
        if (!o[@"rows"] && !o[@"smooth"] && !o[@"layers"] && !o[@"clips"] && !o[@"blink"] &&
            !o[@"dark-fur-edges"] && !behavior.count)
            STFail(@"No change selected. Inspect the sheet first or choose --smooth");
    }
    config[@"sha256"] = STHash(sheet.data);
    NSString *filename = [@"spritesheet." stringByAppendingString:sheet.ext];
    manifest[@"spritesheetPath"] = filename;
    NSArray *poses = nil, *times = nil;
    BOOL replacingLayers = revision && config[@"idleLayers"] != nil;
    if (o[@"layers"]) {
        if (revision) {
            // Layer indices can change. Never apply the old chest band to a different body.
            NSMutableDictionary *behavior = [config[@"behavior"] mutableCopy] ?: [NSMutableDictionary dictionary];
            if (STExists(STPath(o[@"layers"], @"breathing.json"))) behavior[@"motion"] = @"layered";
            config[@"behavior"] = behavior;
        }
        NSUInteger budget = CCPetsStripPixelLimit;
        poses = LoadLayers(o[@"layers"], config, files, &budget);
        NSMutableArray *clock = [NSMutableArray array];
        for (NSUInteger i = 0; i < poses.count; i++)
            [clock addObject:@100];
        times = clock;
    }
    NSUInteger remaining = CCPetsExtensionPixelBudget;
    NSDictionary *clips = LoadClips(o[@"clips"], config, files, o[@"personality"], command, &remaining);
    NSDictionary *pixelBudget = STBudgetReport(remaining);
    if (clips[@"idle"]) {
        poses = clips[@"idle"];
        times = config[@"clips"][@"idle"][@"durationsMs"];
    }
    id blink = config[@"blink"], fixed = config[@"behavior"][@"idleFrame"];
    if (blink)
        STRequire([blink isKindOfClass:NSDictionary.class] && CCPetsIntegerInRange(blink[@"open"], 0, 5) &&
                      CCPetsIntegerInRange(blink[@"closed"], 0, 5),
                  @"Invalid blink");
    if (fixed) STRequire(CCPetsIntegerInRange(fixed, 0, 5), @"Invalid idleFrame");
    if (!revision || clips[@"idle"] || o[@"layers"]) {
        // Legacy cat packs have a fallback blink for the base sheet as well as a layered idle.
        int modes = (fixed != nil) + (blink != nil && !replacingLayers) +
                    (config[@"idleLayers"] != nil) + (config[@"clips"][@"idle"] != nil);
        if (modes > 1)
            STFail(@"Choose only one idle source. Omit --blink, --idle-frame, --layers or the idle clip");
    }
    if (o[@"plan"]) STCheckPlan(o, origin, config);
    files[filename] = sheet.data;
    files[@"pet.json"] = STJSON(manifest);
    files[@"cc-pet.json"] = STJSON(config);
    STRequire([files[@"cc-pet.json"] length] <= 16384, @"cc-pet.json exceeds 16 KiB; reduce the number of actions");
    files[@"install-source.json"] = STJSON(origin);
    for (NSString *file in files)
        STWrite(files[file], STPath(out, file));
    STPreview(out, original ?: sheet, sheet, config, poses, times, fresh, o[@"rows"] != nil, pixelBudget);
    for (NSString *key in clips) {
        if ([key isEqual:@"idle"] && !fresh && !revision) continue;
        STClipGIF(out, key, clips[key], config[@"clips"][key][@"durationsMs"],
                  [config[@"sampling"] isEqual:@"smooth"]);
    }
    if (revision) {
        NSDictionary *review = STReadJSON(STPath(out, @"idle-review.json"), NSDictionary.class);
        NSMutableArray *updated = clips.allKeys.mutableCopy;
        if (o[@"layers"]) [updated addObject:@"layers"];
        return @{
            @"package" : out,
            @"pixelBudget" : pixelBudget,
            @"updated" : [updated sortedArrayUsingSelector:@selector(compare:)],
            @"warnings" : review[@"warnings"]
        };
    }
    // Report CLI diagnostics without adding fields to the runtime sidecar.
    NSMutableDictionary *result = config.mutableCopy;
    result[@"pixelBudget"] = pixelBudget;
    return result;
}
