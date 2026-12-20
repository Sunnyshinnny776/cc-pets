#import "CCPetsPetStudio.h"
#import "CCPetsStudioSkill.h"
#import "CCPetsFormBuilder.h"
#import "CCPetsCLISupport.h"
#import "CCPetsPaths.h"
#import "CCPetsL10n.h"
#import "CCPetsUIStyle.h"

static BOOL ClientDetected(NSString *client) {
    if ([client isEqual:@"codex"]) return CodexCLIDetected() || CCPetsCodexCLIInstalled();
    if ([client isEqual:@"claude"]) return ClaudeCLIDetected() || CCPetsClaudeCLIInstalled();
    return CCPetsDirectoryExists([DefaultAntigravityConfigDirectory() stringByAppendingPathComponent:@"antigravity-cli"])
        || CCPetsFindRealExecutable(@"agy", @"AGY_REAL_BIN") != nil;
}

static NSString *ClientName(NSString *client) {
    return @{@"codex": @"Codex CLI", @"claude": @"Claude Code", @"agy": @"Antigravity CLI"}[client];
}

static NSString *SkillStatus(CCPetsStudioSkill *skill) {
    switch (skill.state) {
        case CCPetsStudioAbsent:
            if (!skill.bundledVersion) return L(@"Skill unavailable");
            return ClientDetected(skill.client) ? L(@"Skill not installed") : L(@"Client not detected");
        case CCPetsStudioUnmanaged: return L(@"Managed outside CC Pets");
        case CCPetsStudioModified: return [NSString stringWithFormat:L(@"v%@ · Locally modified"), skill.installedVersion];
        case CCPetsStudioOutdated: return [NSString stringWithFormat:L(@"v%@ · Update available"), skill.installedVersion];
        case CCPetsStudioNewer: return [NSString stringWithFormat:L(@"v%@ · Newer than bundled"), skill.installedVersion];
        case CCPetsStudioCurrent: return [NSString stringWithFormat:L(@"v%@ · Installed"), skill.installedVersion];
    }
}

@implementation CCPetsPetStudio {
    NSArray<CCPetsStudioSkill *> *_clients;
    NSArray<NSString *> *_prompts;
    NSView *_card;
    NSString *_workspace;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    NSString *home = CCPetsHomeDirectory();
    _workspace = [home stringByAppendingPathComponent:@".cc-pets/workspace"];
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *root = [bundle.bundlePath.pathExtension isEqual:@"app"] ? bundle.resourcePath :
        CCPetsExecutablePath().stringByDeletingLastPathComponent;
    NSString *source = [root stringByAppendingPathComponent:@"Skills/cc-pets-studio"];
    NSMutableArray *clients = [NSMutableArray array];
    for (NSString *identifier in @[@"codex", @"claude", @"agy"]) {
        CCPetsStudioSkill *skill = [[CCPetsStudioSkill alloc] initWithSource:source home:home client:identifier];
        if (skill) [clients addObject:skill];
    }
    _clients = clients;
    _form = [[CCPetsFormBuilder alloc] initWithTitle:L(@"Pet") subtitle:@""];
    _form.subtitleLabel.hidden = YES;
    [_form addView:CCPetsLabel(
        L(@"Install the CC Pets skill. Paste a prompt in a new chat to create or edit a pet."),
        12, NSFontWeightRegular, CCPetsSecondaryInkColor())];
    _card = [_form addGroupWithTitle:@"cc-pets-studio" rows:[self clientRows] footer:nil];

    NSArray *titles = @[L(@"Create a pet"), L(@"Upgrade a pet"), L(@"Add an animation"), L(@"Repair a pet")];
    _prompts = @[
        L(@"Use cc-pets-studio to create an original desktop pet. Ask about my idea and style, then show me a preview before installing."),
        L(@"Use cc-pets-studio to upgrade an installed pet. Let me choose one, keep its identity and show a preview before installation."),
        L(@"Use cc-pets-studio to add an animation. Ask which pet and action I want, preserve existing artwork and settings, and show a preview."),
        L(@"Use cc-pets-studio to diagnose and repair a pet. Ask which pet and issue to check. Preserve unrelated animations and show the result before installation.")
    ];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSButton *copy = [self button:L(@"Copy prompt") action:@selector(copyPrompt:) index:i];
        copy.toolTip = _prompts[i];
        copy.accessibilityLabel = [NSString stringWithFormat:L(@"Copy prompt for %@"), titles[i]];
        [rows addObject:[CCPetsFormBuilder rowWithTitle:titles[i] controls:@[copy]]];
    }
    [_form addGroupTitle:L(@"Prompts") note:nil
        info:L(@"New artwork requires image generation or your own images.")];
    [_form addGroupWithTitle:nil rows:rows footer:nil];
    NSButton *open = [self button:L(@"Open folder") action:@selector(openWorkspace:) index:0];
    [_form addGroupWithTitle:nil rows:@[[CCPetsFormBuilder rowWithTitle:L(@"Studio workspace")
        subtitle:CCPetsTildePath(_workspace) controls:@[open]]] footer:nil];
    return self;
}

- (NSButton *)button:(NSString *)title action:(SEL)action index:(NSInteger)index {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.tag = index;
    button.controlSize = NSControlSizeSmall;
    button.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    return button;
}

- (NSArray<NSView *> *)clientRows {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger i = 0; i < _clients.count; i++) {
        CCPetsStudioSkill *skill = _clients[i];
        NSMutableArray *controls = [NSMutableArray array];
        if (skill.state == CCPetsStudioUnmanaged) {
            [controls addObject:[self button:L(@"Show in Finder") action:@selector(revealSkill:) index:i]];
        } else {
            if (skill.state != CCPetsStudioAbsent)
                [controls addObject:[self button:L(@"Uninstall…") action:@selector(uninstallSkill:) index:i]];
            if (skill.state != CCPetsStudioCurrent && skill.state != CCPetsStudioNewer) {
                NSString *label = skill.state == CCPetsStudioAbsent ? L(@"Install Skill") :
                    skill.state == CCPetsStudioModified ? L(@"Restore…") : L(@"Update");
                NSButton *button = [self button:label action:@selector(installSkill:) index:i];
                button.enabled = skill.bundledVersion.length > 0;
                [controls addObject:button];
            }
        }
        NSView *row = [CCPetsFormBuilder rowWithTitle:ClientName(skill.client)
            subtitle:SkillStatus(skill) controls:controls];
        row.toolTip = CCPetsTildePath(skill.directory);
        [rows addObject:row];
    }
    return rows;
}

- (void)refresh {
    for (CCPetsStudioSkill *skill in _clients) [skill refresh];
    [CCPetsFormBuilder replaceRowsInCard:_card withRows:[self clientRows]];
}

- (void)showMessage:(NSString *)title detail:(NSString *)detail {
    NSAlert *message = [NSAlert new];
    message.messageText = title;
    message.informativeText = detail ?: @"";
    [message beginSheetModalForWindow:_form.view.window completionHandler:nil];
}

- (void)changeSkill:(CCPetsStudioSkill *)skill installing:(BOOL)install approved:(BOOL)approved {
    NSError *error = nil;
    BOOL success = install ? [skill installBackingUpChanges:approved error:&error]
                           : [skill uninstallBackingUpChanges:approved error:&error];
    NSString *backup = skill.backupPath;
    [self refresh];
    if (!success) {
        NSString *detail = error.localizedDescription;
        if (backup) detail = [detail stringByAppendingFormat:@"\n%@", backup];
        [self showMessage:L(@"Could not change the skill") detail:detail];
    } else if (backup) {
        [self showMessage:L(@"Your previous skill was backed up") detail:backup];
    }
}

- (void)confirmSkill:(CCPetsStudioSkill *)skill installing:(BOOL)install {
    BOOL modified = skill.state == CCPetsStudioModified;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:install ? L(@"Restore the bundled skill for %@?") :
        L(@"Uninstall cc-pets-studio from %@?"), ClientName(skill.client)];
    NSString *note = modified ? L(@"Your local changes will be backed up before proceeding.") :
        L(@"Only the skill will be removed. Your pets and workspace will stay on this Mac.");
    alert.informativeText = [NSString stringWithFormat:@"%@\n%@", note, CCPetsTildePath(skill.directory)];
    NSButton *confirm = [alert addButtonWithTitle:install ? L(@"Restore") : L(@"Uninstall")];
    confirm.hasDestructiveAction = !install;
    [alert addButtonWithTitle:L(@"Cancel")];
    [alert beginSheetModalForWindow:_form.view.window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertFirstButtonReturn)
            [self changeSkill:skill installing:install approved:modified];
    }];
}

- (void)installSkill:(NSButton *)button {
    CCPetsStudioSkill *skill = _clients[button.tag];
    if (skill.state == CCPetsStudioModified) [self confirmSkill:skill installing:YES];
    else [self changeSkill:skill installing:YES approved:NO];
}
- (void)uninstallSkill:(NSButton *)button {
    [self confirmSkill:_clients[button.tag] installing:NO];
}
- (void)revealSkill:(NSButton *)button {
    [NSWorkspace.sharedWorkspace selectFile:_clients[button.tag].directory inFileViewerRootedAtPath:@""];
}
- (void)openWorkspace:(id)sender {
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:_workspace withIntermediateDirectories:YES
        attributes:nil error:&error] || ![NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:_workspace isDirectory:YES]]) {
        [self showMessage:L(@"Could not open the workspace") detail:error.localizedDescription];
    }
}
- (void)copyPrompt:(NSButton *)button {
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    if (![pasteboard setString:_prompts[button.tag] forType:NSPasteboardTypeString]) {
        [self showMessage:L(@"Could not copy the prompt") detail:nil];
        return;
    }
    button.title = L(@"Copied");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2), dispatch_get_main_queue(), ^{
        button.title = L(@"Copy prompt");
    });
}
@end
