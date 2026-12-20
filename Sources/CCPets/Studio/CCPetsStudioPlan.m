#import "CCPetsStudioInternal.h"

BOOL STOrganic(NSString *kind) {
    return [kind isEqual:@"creature"] || [kind isEqual:@"humanoid"];
}
static NSArray *Preset(NSString *personality) {
    return @{
        @"balanced" : @[ @1, @{} ],
        @"lively" : @[ @0.7,
                       @{@"stretch" : @5,
                         @"head-tilt" : @5,
                         @"yawn" : @1} ],
        @"aloof" : @[ @1.5,
                      @{@"chin-rest" : @5,
                        @"hair-fix" : @4,
                        @"blush" : @1} ],
        @"lazy" : @[ @1.3,
                     @{@"yawn" : @6,
                       @"stretch" : @5,
                       @"eye-rub" : @4} ],
        @"shy" : @[ @1.15,
                    @{@"blush" : @6,
                      @"hair-fix" : @4} ],
        @"affectionate" : @[ @0.8,
                             @{@"head-tilt" : @5,
                               @"blush" : @5,
                               @"wave" : @6} ]
    }[personality ?: @"balanced"];
}
NSNumber *STInterval(NSString *personality) {
    return Preset(personality)[0];
}

NSDictionary *STActionSettings(NSString *name, NSDictionary *spec, NSString *personality) {
    BOOL legacy = [name isEqual:@"stretch"] || [name isEqual:@"accent"];
    BOOL balanced = !personality || [personality isEqual:@"balanced"];
    NSNumber *weight = spec[@"weight"] ?: Preset(personality)[1][name] ?: (legacy && balanced ? @1 : @3);
    NSNumber *cooldown = spec[@"cooldownSeconds"] ?: (legacy ? @0 : @25);
    if (!CCPetsIntegerInRange(weight, 1, 100) || !CCPetsIntegerInRange(cooldown, 0, 3600))
        STFail(@"%@: expected weight 1-100 and cooldownSeconds 0-3600", name);
    return @{@"weight" : weight, @"cooldownSeconds" : cooldown};
}
BOOL STIsState(NSString *name) {
    return [@[ @"idle", @"sleep", @"wake", @"standby", @"resume" ] containsObject:name];
}

static void ValidateFeatures(NSArray *features) {
    STRequire([features isKindOfClass:NSArray.class], @"Expected a list of plan features");
    NSArray *motions = @[ @"blink", @"twitch", @"swish", @"spin", @"sway", @"pulse" ];
    NSArray *single = @[ @"rows", @"standby", @"resume", @"layered", @"gaze" ];
    NSCountedSet *counts = [[NSCountedSet alloc] initWithArray:features];
    NSUInteger layers = 0;
    for (NSString *key in counts) {
        if ([motions containsObject:key])
            layers += [counts countForObject:key];
        else if (![single containsObject:key] || [counts countForObject:key] != 1)
            STFail(@"Unknown or repeated plan feature: %@", key);
    }
    if ([counts containsObject:@"layered"]) layers++; // Static body
    if ([counts containsObject:@"gaze"] && ![counts containsObject:@"blink"]) layers++;
    STRequire(layers <= 8, @"Planned features require more than 8 layers");
    STRequire(![counts containsObject:@"resume"] || [counts containsObject:@"standby"],
              @"Plan standby together with resume");
}

// Compare the finalized package with the original selections, independently of edits to clips.json.
void STCheckPlan(NSDictionary *opts, NSDictionary *origin, NSDictionary *config) {
    NSString *path = STPath(opts[@"plan"], @"jobs.json");
    NSDictionary *jobs = [NSJSONSerialization JSONObjectWithData:STRead(path, 1024 * 1024) options:0 error:NULL];
    STRequire([jobs isKindOfClass:NSDictionary.class] && [jobs[@"actions"] isKindOfClass:NSDictionary.class] &&
                  [jobs[@"rows"] isKindOfClass:NSArray.class],
              @"Invalid plan jobs.json");
    STRequire(origin[@"new"] ? [origin[@"name"] isEqual:jobs[@"name"]] && !jobs[@"sourceSha256"]
                             : [origin[@"sha256"] isEqual:jobs[@"sourceSha256"]],
              @"Plan source does not match build input");
    STRequire([jobs[@"rows"] count] == [config[@"rows"] unsignedIntegerValue], @"Plan row count mismatch");
    STRequire([jobs[@"kind"] isEqual:opts[@"kind"]], @"Use the same --kind as the plan");
    STRequire([jobs[@"personality"] isEqual:opts[@"personality"] ?: @"balanced"],
              @"Use the same --personality as the plan");
    NSArray *features = jobs[@"features"] ?: @[];
    ValidateFeatures(features);
    NSDictionary *clips = config[@"clips"];
    NSMutableArray *missing = [NSMutableArray array];
    for (NSString *key in jobs[@"actions"]) {
        STRequire(CCPetsValidActionName(key) && !STIsState(key), @"Invalid action in plan");
        if (!clips[key]) [missing addObject:[@"clip:" stringByAppendingString:key]];
    }
    NSCountedSet *available = [NSCountedSet set];
    if (opts[@"rows"]) [available addObject:@"rows"];
    if (clips[@"standby"] || clips[@"sleep"]) [available addObject:@"standby"];
    if (clips[@"resume"] || clips[@"wake"]) [available addObject:@"resume"];
    if ([config[@"behavior"][@"motion"] isEqual:@"layered"]) [available addObject:@"layered"];
    for (NSDictionary *part in config[@"idleLayers"][@"parts"]) {
        [available addObject:part[@"motion"]];
        if ([part[@"gaze"] boolValue]) [available addObject:@"gaze"];
    }
    for (NSString *key in features) {
        if ([available containsObject:key])
            [available removeObject:key];
        else
            [missing addObject:[@"feature:" stringByAppendingString:key]];
    }
    if (missing.count)
        STFail(@"Missing planned items: %@", [[missing sortedArrayUsingSelector:@selector(compare:)]
                                                componentsJoinedByString:@", "]);
}

NSDictionary *STPlan(NSString *out, NSString *name, STSheet *sheet, NSUInteger rows, NSDictionary *opts) {
    NSString *kind = opts[@"kind"], *personality = opts[@"personality"] ?: @"balanced";
    NSArray *features = opts[@"features"] ?: @[];
    ValidateFeatures(features);
    NSDictionary *guides = @{
        @"creature" : @[
            @"Use only visible anatomy. Keep contact points grounded.", @"rest", @"rouse",
            @"a small spontaneous gesture"
        ],
        @"humanoid" : @[
            @"Preserve facial identity, hair, clothing and proportions. Use natural hand poses. Do not add animal features. Keep the support point fixed.",
            @"sit and doze off", @"open eyes, rub one eye and return to rest", @"a subtle nod"
        ],
        @"machine" : @[
            @"Keep rigid surfaces rigid. Use existing indicators, lenses or joints.", @"enter low power",
            @"power up", @"a sensor sweep or indicator pulse"
        ],
        @"object" : @[
            @"Keep the silhouette and support point. Only move existing movable elements.", @"settle",
            @"return to ready", @"one short movement with a soft stop"
        ],
        @"abstract" : @[
            @"Preserve geometry, color identity and center. Vary phase or intensity.", @"reduce energy",
            @"restore energy", @"one ripple or light pulse"
        ]
    };
    NSArray *cues = guides[kind];
    NSString *prompt =
        [@"Match the supplied identity and style. Transparent background, equal cells, shared scale and registration, no cutoffs, labels or new features. "
            stringByAppendingString:cues[0]];
    if (!STOrganic(kind))
        prompt = [prompt stringByAppendingString:@" Do not add a face, limbs, ears, a tail or animal gestures."];
    NSMutableArray *jobs = [NSMutableArray array];
    for (NSUInteger r = 0; r < rows; r++) {
        NSString *note = [STRole(r) stringByAppendingString:@", return smoothly to idle."];
        if (!r)
            note =
                @"Quiet seamless idle. Lock the camera, silhouette scale, support point and head height. Keep facial landmarks aligned, including the last-to-first seam. No head lift, bob, zoom or exaggerated breathing. Use small local changes only. Put big gestures in separate clips.";
        if (r >= 9)
            note = [NSString
                stringWithFormat:@"Eight fixed orientations clockwise from %lu degrees, step 22.5, zero is up.",
                                 (unsigned long)(r - 9) * 180];
        [jobs addObject:@{
            @"file" : [NSString stringWithFormat:@"%lu.png", (unsigned long)r],
            @"frames" : @(STRowLength(r)),
            @"role" : STRole(r),
            @"prompt" : [NSString stringWithFormat:@"Create %lu full poses in a single horizontal strip. %@",
                                                   (unsigned long)STRowLength(r), note]
        }];
    }
    NSArray *chosen=opts[@"actions"] ?: @{@"humanoid":@[@"yawn",@"stretch",@"chin-rest",@"head-tilt",@"eye-rub"],
                                         @"creature":@[@"yawn",@"stretch"]}[kind] ?: @[];
    BOOL stretch = [chosen containsObject:@"stretch"], accent = [chosen containsObject:@"accent"];
    STRequire(!(stretch && accent), @"Use only one of stretch and accent");
    NSMutableDictionary *optional = [@{@"standby" : cues[1], @"resume" : cues[2]} mutableCopy];
    if (!stretch && !accent) optional[@"accent"] = cues[3];
    NSDictionary *gestures = @{
        @"yawn" : @[
            @"Eyelids droop, gently yawn, mouth closes and return to neutral.", @[ @160, @240, @580, @250, @180 ]
        ],
        @"stretch" : @[
            @"Gather in, extend into a full relaxed stretch, release without yawning.",
            @[ @160, @260, @580, @240, @180 ]
        ],
        @"chin-rest" : @[
            @"Rest the chin on a hand or paw, daydream briefly, then release.", @[ @220, @280, @850, @260, @200 ]
        ],
        @"head-tilt" :
            @[ @"Tilt the head curiously to one side and slowly straighten.", @[ @160, @220, @560, @260, @160 ] ],
        @"hair-fix" : @[
            @"Brush a loose lock of existing hair aside, let it settle, lower the hand.",
            @[ @180, @220, @300, @270, @200 ]
        ],
        @"blush" : @[
            @"A shy downward glance, cheeks flush, recover the original expression.",
            @[ @160, @220, @600, @260, @160 ]
        ],
        @"eye-rub" : @[
            @"Close the eyes, briefly rub one eye, reopen and lower the hand or paw.",
            @[ @180, @180, @400, @180, @200 ]
        ],
        @"wave" : @[ @"Lift one hand or paw, wave and return to rest.", @[ @180, @200, @180, @200, @180 ] ],
        @"nod" : @[ @"Dip the head slightly, pause and raise it.", @[ @160, @200, @220, @240 ] ]
    };
    NSMutableDictionary *timings = [NSMutableDictionary dictionary], *actions = [NSMutableDictionary dictionary];
    for (NSString *key in chosen) {
        STRequire(CCPetsValidActionName(key) && !STIsState(key), @"Invalid gesture name");
        NSArray *times = gestures[key][1] ?: @[ @180, @220, @420, @180 ];
        NSString *note =
            gestures[key][0]
                ?: [NSString stringWithFormat:@"Perform the requested %@ motion and return to rest.", key];
        actions[key] =
            @{@"file" : [key stringByAppendingPathExtension:@"png"],
              @"frames" : @(times.count),
              @"prompt" : note};
        NSMutableDictionary *entry = [STActionSettings(key, @{@"cooldownSeconds" : @25}, personality) mutableCopy];
        entry[@"durationsMs"] = times;
        timings[key] = entry;
    }
    NSMutableDictionary *states = [NSMutableDictionary dictionary];
    for (NSString *key in @[ @"standby", @"resume" ]) {
        if (![features containsObject:key]) continue;
        NSArray *times = [key isEqual:@"standby"] ? @[ @1800, @1200 ] : @[ @200, @320, @160 ];
        timings[key] = times;
        states[key] = @{@"file" : [key stringByAppendingPathExtension:@"png"],
                        @"frames" : @(times.count), @"prompt" : optional[key]};
        [optional removeObjectForKey:key];
    }
    NSMutableDictionary *plan = [@{
        @"kind" : kind,
        @"personality" : personality,
        @"sharedPrompt" : prompt,
        @"rows" : jobs,
        @"actions" : actions,
        @"states" : states,
        @"features" : features,
        @"optionalClips" : optional,
        @"motion" : [features containsObject:@"layered"] ? @"layered" : (STOrganic(kind) ? @"subtle" : @"none")
    } mutableCopy];
    if (STOrganic(kind))
        plan[@"breathingGuide"] =
            @"If a stationary body layer is available, mark the chest band between shoulders and waist, with separate accessories. Keep feet and face out of that band. Otherwise retain subtle breathing.";
    if (STOrganic(kind))
        plan[@"eyeGuide"] =
            @"For visible eyes, separate aligned open eyes over a closed-eye face (blink, pose open), or paint a closed-eye patch over the open face (blink, pose closed). Use gaze only on open patches with safe margins. Use twitch on independent hinged parts and swish on a flexible tail if present. Omit unsupported features.";
    if (timings.count) {
        STDirectory(STPath(out, @"actions"));
        STWrite(STJSON(timings), STPath(out, @"actions/clips.json"));
    }
    if (sheet) {
        plan[@"sourceSha256"] = STHash(sheet.data);
        STWrite(STContact(sheet, NO).png, STPath(out, @"idle.png"));
        STWrite(STContact(sheet, YES).png, STPath(out, @"references.png"));
    } else
        plan[@"name"] = name;
    STWrite(STJSON(plan), STPath(out, @"jobs.json"));
    return @{@"plan" : STPath(out, @"jobs.json"), @"kind" : kind, @"rows" : @(rows)};
}
