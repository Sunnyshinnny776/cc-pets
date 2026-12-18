#import "CCPetsStudioSkill.h"
#import <assert.h>

static void Write(NSString *text, NSString *path) {
    assert([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        assert(argc == 3);
        NSString *home = @(argv[2]);
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *source = [home stringByAppendingPathComponent:@"bundled"];
        assert([fm copyItemAtPath:@(argv[1]) toPath:source error:NULL]);
        NSString *version = [source stringByAppendingPathComponent:@"VERSION"];
        Write(@"1.0.0", version);
        CCPetsStudioSkill *codex = [[CCPetsStudioSkill alloc] initWithSource:source home:home client:@"codex"];
        CCPetsStudioSkill *claude = [[CCPetsStudioSkill alloc] initWithSource:source home:home client:@"claude"];
        CCPetsStudioSkill *agy = [[CCPetsStudioSkill alloc] initWithSource:source home:home client:@"agy"];
        assert([codex.directory hasSuffix:@"/.agents/skills/cc-pets-studio"]);
        assert([claude.directory hasSuffix:@"/.claude/skills/cc-pets-studio"]);
        assert([agy.directory hasSuffix:@"/.gemini/antigravity-cli/skills/cc-pets-studio"]);
        for (CCPetsStudioSkill *item in @[codex, claude, agy]) {
            assert(item.state == CCPetsStudioAbsent);
            assert(![fm fileExistsAtPath:item.directory.stringByDeletingLastPathComponent]);
        }
        assert([codex installBackingUpChanges:NO error:NULL]);
        assert(codex.state == CCPetsStudioCurrent && [codex.installedVersion isEqual:@"1.0.0"]);
        assert(![fm fileExistsAtPath:claude.directory] && ![fm fileExistsAtPath:agy.directory]);
        assert([codex installBackingUpChanges:NO error:NULL]);
        assert([claude installBackingUpChanges:NO error:NULL]);
        Write(@"1.1.0", version);
        CCPetsStudioSkill *update = [[CCPetsStudioSkill alloc] initWithSource:source home:home client:@"codex"];
        assert(update.state == CCPetsStudioOutdated);
        assert([update installBackingUpChanges:NO error:NULL]);
        assert([update.installedVersion isEqual:@"1.1.0"]);
        [codex refresh];
        assert(codex.state == CCPetsStudioNewer && ![codex installBackingUpChanges:NO error:NULL]);
        // Simulate an intact receipt written before the beta version reset.
        NSString *receipt = [codex.directory stringByAppendingPathComponent:@".cc-pets-install.json"];
        NSMutableDictionary *legacy = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:receipt]
            options:NSJSONReadingMutableContainers error:NULL];
        assert([legacy[@"versionEpoch"] isEqual:@1]);
        [legacy removeObjectForKey:@"versionEpoch"];
        NSData *data = [NSJSONSerialization dataWithJSONObject:legacy options:0 error:NULL];
        assert([data writeToFile:receipt atomically:YES]);
        [codex refresh];
        assert(codex.state == CCPetsStudioOutdated);
        Write(@"1.0.0", version);
        assert([codex installBackingUpChanges:NO error:NULL] && codex.state == CCPetsStudioCurrent);
        Write(@"1.1.0", version);
        [update refresh];
        assert([update installBackingUpChanges:NO error:NULL]);
        NSString *script = [update.directory stringByAppendingPathComponent:@"references/gestures.md"];
        Write(@"local changes", script);
        assert(![update installBackingUpChanges:NO error:NULL]);
        assert(update.state == CCPetsStudioModified);
        assert(![update uninstallBackingUpChanges:NO error:NULL]);
        assert([update installBackingUpChanges:YES error:NULL]);
        NSString *backup = [update.backupPath stringByAppendingPathComponent:@"references/gestures.md"];
        assert([[NSString stringWithContentsOfFile:backup encoding:NSUTF8StringEncoding error:NULL] isEqual:@"local changes"]);
        assert(update.state == CCPetsStudioCurrent);
        assert([update uninstallBackingUpChanges:NO error:NULL]);
        assert(update.state == CCPetsStudioAbsent && [fm fileExistsAtPath:backup]);
        NSString *custom = [claude.directory stringByAppendingPathComponent:@"personal.txt"];
        Write(@"mine", custom);
        [claude refresh];
        assert(claude.state == CCPetsStudioModified);
        assert([claude uninstallBackingUpChanges:YES error:NULL]);
        assert([fm fileExistsAtPath:[claude.backupPath stringByAppendingPathComponent:@"personal.txt"]]);
        assert([fm createDirectoryAtPath:agy.directory withIntermediateDirectories:YES attributes:nil error:NULL]);
        Write(@"manual", [agy.directory stringByAppendingPathComponent:@"SKILL.md"]);
        [agy refresh];
        assert(agy.state == CCPetsStudioUnmanaged);
        assert(![agy installBackingUpChanges:YES error:NULL] && ![agy uninstallBackingUpChanges:YES error:NULL]);
        assert([fm createSymbolicLinkAtPath:codex.directory withDestinationPath:source error:NULL]);
        [codex refresh];
        assert(codex.state == CCPetsStudioUnmanaged && ![codex uninstallBackingUpChanges:YES error:NULL]);
        assert([fm fileExistsAtPath:version]);
        puts("Studio opt-in, client isolation, updates, backups and uninstall passed");
    }
    return 0;
}
