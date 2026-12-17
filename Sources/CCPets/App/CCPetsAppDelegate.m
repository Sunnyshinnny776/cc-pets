#import "CCPetsFrameStore.h"
// AppDelegate 主干：启动、退出、窗口跟随。各功能模块在 CCPetsAppDelegate+<模块>.m 里，
// 共享常量和跨文件的方法声明见 CCPetsAppDelegate+Private.h。
#import "CCPetsAppDelegate+Private.h"
#import "CCPetsOpenCommand.h"
#import "CCPetsProviderRegistry.h"

@implementation CCPetsBubbleContainerView
@end

@implementation CCPetsStatusClickButton
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor];
}
@end

@implementation CCPetsApprovalBadgeView
- (void)setCount:(NSUInteger)count {
    if (_count == count) return;
    _count = count;
    self.hidden = count == 0;
    self.needsDisplay = YES;
}
- (void)setFillColor:(NSColor *)fillColor {
    if ([_fillColor isEqual:fillColor]) return;
    _fillColor = fillColor;
    self.needsDisplay = YES;
}
// 角标压在圆形状态图标的右上角，但不能把那颗按钮的点击吃掉。
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.count == 0) return;
    // 描边是给玻璃卡片准备的：审批色和卡片背景都偏亮，没有这圈白边角标会糊在一起。
    NSRect circle = NSInsetRect(self.bounds, 1.0, 1.0);
    NSBezierPath *fill = [NSBezierPath bezierPathWithOvalInRect:circle];
    [(self.fillColor ?: [NSColor colorWithRed:0.86 green:0.24 blue:0.24 alpha:1]) setFill];
    [fill fill];
    fill.lineWidth = 1.5;
    [[NSColor colorWithWhite:1 alpha:0.92] setStroke];
    [fill stroke];
    BOOL overflow = self.count > 9;
    NSString *text = overflow ? @"9+" : @(self.count).stringValue;
    NSDictionary *attributes = @{
        NSFontAttributeName: [NSFont systemFontOfSize:overflow ? 8.5 : 10
            weight:NSFontWeightBold],
        NSForegroundColorAttributeName: NSColor.whiteColor
    };
    NSSize size = [text sizeWithAttributes:attributes];
    [text drawAtPoint:NSMakePoint(NSMidX(self.bounds) - size.width / 2.0,
        NSMidY(self.bounds) - size.height / 2.0) withAttributes:attributes];
}
@end

@implementation AppDelegate
- (NSString *)applicationSupportDirectory {
    return ApplicationSupportDirectory();
}
// 只有一个「好」按钮的提示框，各模块报错 / 告知结果都用它。桌宠是 LSUIElement，
// 不先激活的话弹窗会开在其他 App 后面。
- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = message;
    [alert addButtonWithTitle:L(@"OK")];
    [alert runModal];
}
// 主菜单：应用、编辑、窗口三项。
//
// ⌘C/⌘V/⌘A/⌘Z 不是 NSTextView 自己处理的：按键先走 NSApp.mainMenu 的
// performKeyEquivalent:，命中菜单项之后才沿响应者链发 copy: / paste: 这些消息。
// 这个 app 是 LSUIElement，以前没设主菜单时，台词编辑器里这些快捷键全部落空。
//
// 平时是 Accessory，菜单栏不显示，这份菜单只是一张快捷键路由表；主窗口打开期间切成 Regular，
// 它就是用户看到的菜单栏。第一项按 AppKit 约定当作应用菜单，标题不显示，显示的是 App 名。
// 桌宠面板是 NSNonactivatingPanel，点它根本不激活 app，碰不到这里。
//
// 编辑项的 action 一律留给响应者链（target 为 nil），谁是第一响应者谁处理——写死 target 的话
// 编辑器之外的文本框就用不上了。没有「隐藏」：hide: 会把桌宠浮窗一起藏起来。
- (void)installMainMenu {
    // AppKit 可能已创建只有应用项的菜单，仍需要装入完整的编辑快捷键。
    NSMenu *mainMenu = [NSMenu new];

    NSMenuItem *appItem = [mainMenu addItemWithTitle:@"CC Pets" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"CC Pets"];
    [appMenu addItemWithTitle:L(@"About CC Pets") action:@selector(showAboutPanel:) keyEquivalent:@""].target = self;
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:L(@"Settings…") action:@selector(openMainWindow:) keyEquivalent:@","].target = self;
    [appMenu addItemWithTitle:L(@"Multi-Account") action:@selector(openAccountsPage:) keyEquivalent:@""].target = self;
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:L(@"Quit CC Pets") action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
    appItem.submenu = appMenu;

    NSMenuItem *editItem = [mainMenu addItemWithTitle:L(@"Edit") action:nil keyEquivalent:@""];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:L(@"Edit")];
    NSArray<NSArray *> *entries = @[
        @[L(@"Undo"), NSStringFromSelector(@selector(undo:)), @"z", @(NSEventModifierFlagCommand)],
        @[L(@"Redo"), NSStringFromSelector(@selector(redo:)), @"z",
          @(NSEventModifierFlagCommand | NSEventModifierFlagShift)],
        @[@"-", @"", @"", @0],
        @[L(@"Cut"), NSStringFromSelector(@selector(cut:)), @"x", @(NSEventModifierFlagCommand)],
        @[L(@"Copy"), NSStringFromSelector(@selector(copy:)), @"c", @(NSEventModifierFlagCommand)],
        @[L(@"Paste"), NSStringFromSelector(@selector(paste:)), @"v", @(NSEventModifierFlagCommand)],
        @[L(@"Delete"), NSStringFromSelector(@selector(delete:)), @"", @0],
        @[L(@"Select All"), NSStringFromSelector(@selector(selectAll:)), @"a", @(NSEventModifierFlagCommand)],
    ];
    for (NSArray *entry in entries) {
        if ([entry[0] isEqualToString:@"-"]) {
            [editMenu addItem:NSMenuItem.separatorItem];
            continue;
        }
        NSMenuItem *item = [editMenu addItemWithTitle:entry[0]
            action:NSSelectorFromString(entry[1]) keyEquivalent:entry[2]];
        item.keyEquivalentModifierMask = (NSEventModifierFlags)[entry[3] unsignedIntegerValue];
    }
    editItem.submenu = editMenu;

    NSMenuItem *windowItem = [mainMenu addItemWithTitle:L(@"Window") action:nil keyEquivalent:@""];
    NSMenu *windowMenu = [[NSMenu alloc] initWithTitle:L(@"Window")];
    [windowMenu addItemWithTitle:L(@"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [windowMenu addItemWithTitle:L(@"Close") action:@selector(performClose:) keyEquivalent:@"w"];
    windowItem.submenu = windowMenu;
    NSApp.windowsMenu = windowMenu;

    NSApp.mainMenu = mainMenu;
}
- (void)openMainWindow:(id)sender {
    [CCPetsMainWindowController presentPage:nil];
}
- (void)openAccountsPage:(id)sender {
    [CCPetsMainWindowController presentPage:CCPetsMainWindowPageAccounts];
}
- (void)openWindowRequested:(NSNotification *)notification {
    NSString *page = notification.userInfo[@"page"];
    [CCPetsMainWindowController presentPage:[page isKindOfClass:NSString.class] && page.length > 0 ? page : nil];
}
- (NSDictionary *)petCardSnapshot {
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    snapshot[@"sheet"] = self.petView.sheet;
    snapshot[@"rowCount"] = @(self.petView.spriteRowCount);
    NSDictionary *option = [self petOptionWithID:self.petView.currentPetID inOptions:[self petOptions]];
    snapshot[@"name"] = [option[@"name"] isKindOfClass:NSString.class] ? option[@"name"] : nil;
    NSString *state = self.hasAgentStatus && self.lastStatusState.length > 0 ? self.lastStatusState : @"idle";
    snapshot[@"state"] = state;
    // 和状态卡标题同一句（"Claude · 思考中"），没有会话时就是待机。
    snapshot[@"status"] = self.hasAgentStatus && self.statusTitleLabel.stringValue.length > 0
        ? self.statusTitleLabel.stringValue : L(@"Idle");
    snapshot[@"statusColor"] = [self statusColorForState:state];
    // 宠物口吻的那句（状态卡副行），概览页拿来当宠物头上的气泡。
    if (self.hasAgentStatus && self.statusDetailLabel.stringValue.length > 0) {
        snapshot[@"detail"] = self.statusDetailLabel.stringValue;
    }
    snapshot[@"approvals"] = @([self pendingApprovalSessionRecords].count);
    NSUInteger sessions = 0;
    for (NSDictionary *record in self.agentSessionRecords.allValues) {
        if ([self isAgentSessionRecordLive:record]) sessions++;
    }
    snapshot[@"sessions"] = @(sessions);
    return snapshot;
}
// 合并到下一轮 runloop 再发：一条 Agent 事件会同时改状态、会话和审批，没必要让名片刷三遍；
// 而且取快照时会顺带清理离线会话，清理又会走到这里，同步发会在刷新途中再触发刷新。
- (void)notePetCardChanged {
    static BOOL pending;
    if (pending) return;
    pending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        pending = NO;
        [NSNotificationCenter.defaultCenter postNotificationName:CCPetsPetCardDidChangeNotification
            object:nil];
    });
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    // 没有主菜单的话，台词编辑器里 ⌘C/⌘V/⌘A/⌘Z 全部没反应。
    [self installMainMenu];
    // 迁移旧集成，并自动登记官方 ~/.claude / ~/.codex。其他目录永远不自动扫描。
    NSString *profileMigrationError = nil;
    if (!CCPetsMigrateManagedDefaultProfiles(&profileMigrationError) && profileMigrationError.length > 0) {
        fprintf(stderr, "%s\n", profileMigrationError.UTF8String);
    }
    profileMigrationError = nil;
    if (!CCPetsEnsureOfficialDefaultProfiles(&profileMigrationError) && profileMigrationError.length > 0) {
        fprintf(stderr, "%s\n", profileMigrationError.UTF8String);
    }
    // `cc-pets open` 在桌宠已运行时靠这条通知开窗，不走 reopen 事件：每个终端启动 CLI 都会
    // `open -g` 一次桌宠，借 reopen 开窗会让每开一个终端就弹一次主窗口。
    [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(openWindowRequested:)
        name:CCPetsOpenWindowNotificationName() object:nil
        suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    // 台词全在这个文件里，代码里没有第二份。首次启动先从默认词库拷一份出来，
    // 否则新装的桌宠一句话都不会说。
    PetPhrasesEnsureFileExists();
    // 没改过的默认台词跟着界面语言走（例如英文系统上从旧版升级上来的用户）。
    PetPhrasesAdoptLanguageDefaults();
    // Node 端（cc-pets、hook、CC Bridge）读这个文件决定输出语言。
    CCPetsWriteLanguageFile();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageDidChange:)
        name:CCPetsLanguageDidChangeNotification object:nil];
    if (![NSUserDefaults.standardUserDefaults boolForKey:PetInteractionPhrasesV1MigratedKey] &&
        PetPhrasesEnsureInteractionSections()) {
        [NSUserDefaults.standardUserDefaults setBool:YES
            forKey:PetInteractionPhrasesV1MigratedKey];
    }
    self.managedByCLI = [NSProcessInfo.processInfo.arguments containsObject:@"--managed"];
    NSString *binaryDir = NSProcessInfo.processInfo.arguments.firstObject.stringByStandardizingPath.stringByDeletingLastPathComponent;
    NSBundle *mainBundle = NSBundle.mainBundle;
    BOOL runsFromAppBundle = [mainBundle.bundlePath.pathExtension.lowercaseString isEqualToString:@"app"];
    self.binaryDirectory = runsFromAppBundle && mainBundle.resourcePath.length > 0
        ? mainBundle.resourcePath
        : binaryDir;
    // 必须在 waitForPetOptions 之前：否则自己的目录还空着、素材全在 Codex 那边时，
    // 会先弹一次"没有找到桌宠素材"，等用户点完重新扫描才导入。
    if ([NSUserDefaults.standardUserDefaults boolForKey:ImportCodexPetsKey]) ImportCodexPets();
    NSArray<NSDictionary *> *petOptions = [self waitForPetOptions];
    if (petOptions.count == 0) {
        [NSApp terminate:nil];
        return;
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults registerDefaults:@{StatusBubbleExpandedKey: @YES,
        CodexUsageDisplayModeKey: @"subscription",
        ClaudeUsageDisplayModeKey: @"subscription",
        AntigravityUsageDisplayModeKey: @"subscription"}];
    [defaults registerDefaults:@{
        SystemCPUEnabledKey: @YES,
        SystemTemperatureEnabledKey: @YES,
        SystemMemoryEnabledKey: @YES,
        PetInteractionEnabledKey: @YES,
        PetInteractionHeartThresholdKey: @3,
        PetInteractionAnnoyedThresholdKey: @10,
        PetInteractionIntervalKey: @1.2,
        BridgeBadgeEnabledKey: @YES,
        BridgeNotificationKey: @NO
    }];
    if (![defaults boolForKey:StatusBubblePreferenceV2Key]) {
        [defaults setBool:YES forKey:StatusBubbleExpandedKey];
        [defaults setBool:YES forKey:StatusBubblePreferenceV2Key];
    }
    self.statusBubbleExpanded = [defaults boolForKey:StatusBubbleExpandedKey];
    PetMigrateRenamedBuiltinSprite(defaults);
    NSString *selected = [defaults stringForKey:PetSelectedSpriteKey];
    if (selected.length > 0 && ![selected containsString:@":"]) selected = [@"builtin:" stringByAppendingString:selected];
    NSDictionary *selectedOption = [self petOptionWithID:selected inOptions:petOptions] ?: petOptions.firstObject;
    selected = selectedOption[@"id"];
    NSString *spritePath = selectedOption[@"path"];
    NSImage *image = LoadPetPlaybackImage(spritePath, CCPetsPetDecodeCellSize(),
        [selectedOption[@"spriteRowCount"] integerValue] ?: 9);
    if (!image) {
        fprintf(stderr, "%s\n", [NSString stringWithFormat:L(@"Can't read the pet sprite: %@"), spritePath].UTF8String);
        [NSApp terminate:nil];
        return;
    }

    NSSize size = NSMakeSize(230, 170);
    self.panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    self.panel.opaque = NO;
    self.panel.backgroundColor = NSColor.clearColor;
    self.panel.hasShadow = NO;
    self.panel.level = NSFloatingWindowLevel;
    self.panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorCanJoinAllApplications;
    // 与 1.0 一致：透明背景交给 AppKit 原生拖动；PetView 通过
    // mouseDownCanMoveWindow=NO 保留自己的点击和奔跑动画拖动，两条路径按命中区隔离。
    self.panel.movableByWindowBackground = YES;
    self.panel.hidesOnDeactivate = NO;

    NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    self.panel.contentView = root;
    NSInteger spriteRowCount = [selectedOption[@"spriteRowCount"] integerValue] ?: 9;
    self.petView = [[PetView alloc] initWithFrame:NSMakeRect(43, 0, 144, 150)
        sheet:image rowCount:spriteRowCount spritePath:spritePath];
    self.petView.currentPetID = selected;
    // 台词层要知道现在是哪只宠物，才能去找它的专属词库。启动这一处和 switchPetToID:
    // 那一处是仅有的两个入口——删除宠物后的回落也走 switchPetToID:。
    PetPhrasesSetCurrentPetID(selected);
    __weak typeof(self) weakSelf = self;
    self.petView.pocketHoverChanged = ^(BOOL hovering) {
        weakSelf.pocketHovering = hovering;
        if (hovering) [weakSelf showQuotaDashboard];
        else [weakSelf scheduleQuotaDashboardHide];
    };
    self.petView.petOptionsRequested = ^NSArray<NSDictionary *> *{
        return [weakSelf petOptions] ?: @[];
    };
    self.petView.pendingUpdateVersionRequested = ^NSString *{
        return weakSelf.updating ? nil : weakSelf.pendingUpdateVersion;
    };
    self.petView.switchPetRequested = ^(NSString *petID) {
        [weakSelf switchPetToID:petID];
    };
    self.petView.deletePetRequested = ^BOOL(NSString *petID) {
        return [weakSelf deletePetWithID:petID];
    };
    self.petView.dragStateChanged = ^(BOOL dragging) {
        weakSelf.petDragging = dragging;
        if (!dragging) [weakSelf scheduleQuotaDashboardHide];
    };
    self.petView.interactionPhraseRequested = ^(NSString *tag) {
        NSString *text = PetPhraseForTag(tag, [weakSelf speechSlots]);
        if (text.length > 0) [weakSelf presentSpeechText:text];
    };
    // 附属面板的跟随必须挂在窗口自身的移动通知上，不能只挂 PetView 的拖动回调：
    // panel 开了 movableByWindowBackground，按在 PetView 之外的透明边上时由 AppKit
    // 直接搬窗口，PetView 的 mouseDragged 根本不触发，气泡就会留在原地。
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(petWindowDidMove:)
        name:NSWindowDidMoveNotification object:self.panel];
    [root addSubview:self.petView];
    // 有新版本时挂在宠物右上角的「↑」角标：气泡只冒一会儿，角标一直在，点一下弹更新窗口。
    // 底子用和状态卡、气泡同一套 CCPetsGlassView，跟着面板主题和压暗档位走。
    // 在 petView 之后加入，点击先落到角标上。
    NSView *updateBadge = [[NSView alloc] initWithFrame:NSMakeRect(
        NSMaxX(self.petView.frame) - 30, NSMaxY(self.petView.frame) - 28,
        PetUpdateBadgeSize, PetUpdateBadgeSize)];
    updateBadge.hidden = YES;
    self.updateBadgeGlass = [[CCPetsGlassView alloc]
        initWithFrame:updateBadge.bounds material:NSVisualEffectMaterialPopover
        appearance:NSAppearanceNameAqua cornerRadius:PetUpdateBadgeSize / 2.0];
    self.updateBadgeGlass.edgeShadeHeight = 4;
    self.updateBadgeGlass.edgeShadeAlpha = 0.5;
    self.updateBadgeGlass.usesWidgetGlass = YES;
    [updateBadge addSubview:self.updateBadgeGlass];
    self.updateBadgeArrow = [[NSImageView alloc] initWithFrame:updateBadge.bounds];
    self.updateBadgeArrow.imageScaling = NSImageScaleNone;
    self.updateBadgeArrow.image = [[NSImage imageWithSystemSymbolName:@"arrow.up"
        accessibilityDescription:L(@"Update available")] imageWithSymbolConfiguration:
        [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightBold]];
    [updateBadge addSubview:self.updateBadgeArrow];
    CCPetsStatusClickButton *updateClick = [[CCPetsStatusClickButton alloc]
        initWithFrame:updateBadge.bounds];
    updateClick.bordered = NO;
    updateClick.transparent = YES;
    updateClick.title = @"";
    updateClick.target = self;
    updateClick.action = @selector(updateBubbleClicked:);
    [updateBadge addSubview:updateClick];
    self.updateBadgeButton = updateClick;
    self.updateBadgeView = updateBadge;
    [root addSubview:updateBadge];
    [self applyUpdateBadgeStyle];

    NSSize statusGlassSize = NSMakeSize(340, PetStatusBodyHeight);
    NSSize statusSize = NSMakeSize(statusGlassSize.width + 12, statusGlassSize.height + 12);
    self.statusPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0,
        statusSize.width, statusSize.height)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    self.statusPanel.opaque = NO;
    self.statusPanel.backgroundColor = NSColor.clearColor;
    self.statusPanel.hasShadow = NO;
    self.statusPanel.ignoresMouseEvents = NO;
    self.statusPanel.level = NSFloatingWindowLevel;
    self.statusPanel.collectionBehavior =
        NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.statusPanel.hidesOnDeactivate = NO;
    NSView *statusRoot = [[NSView alloc] initWithFrame:NSMakeRect(
        0, 0, statusSize.width, statusSize.height)];
    NSView *statusShadow = [[NSView alloc] initWithFrame:NSMakeRect(
        6, 6, statusGlassSize.width, statusGlassSize.height)];
    self.statusShadowView = statusShadow;
    statusShadow.wantsLayer = YES;
    statusShadow.layer.cornerRadius = statusGlassSize.height / 2.0;
    statusShadow.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.01].CGColor;
    statusShadow.layer.cornerCurve = kCACornerCurveContinuous;
    statusShadow.layer.shadowColor = NSColor.blackColor.CGColor;
    statusShadow.layer.shadowOpacity = 0.24;
    statusShadow.layer.shadowRadius = 8;
    statusShadow.layer.shadowOffset = NSMakeSize(0, -3);
    CGPathRef statusShadowPath = CGPathCreateWithRoundedRect(
        statusShadow.bounds, statusGlassSize.height / 2.0,
        statusGlassSize.height / 2.0, NULL);
    statusShadow.layer.shadowPath = statusShadowPath;
    CGPathRelease(statusShadowPath);
    [statusRoot addSubview:statusShadow];

    self.statusGlass = [[CCPetsGlassView alloc]
        initWithFrame:NSMakeRect(6, 6, statusGlassSize.width, statusGlassSize.height)
        material:NSVisualEffectMaterialPopover appearance:NSAppearanceNameAqua
        cornerRadius:statusGlassSize.height / 2.0];
    // 胶囊比面板矮，边缘高光占比更大；10pt / 0.6 是对照截图里深色背景下刚好压住的值。
    self.statusGlass.edgeShadeHeight = 10;
    self.statusGlass.edgeShadeAlpha = 0.6;
    self.statusGlass.usesWidgetGlass = YES;

    self.statusTitleLabel = [NSTextField labelWithString:@""];
    // 层级是反的：宠物是主角，事实退成眉标。
    // 标题 11 Medium 浅灰只负责"到底在干什么"这个锚点，副行 14 Medium 深色才是正文。
    self.statusTitleLabel.frame = NSMakeRect(20, 34, statusGlassSize.width - 80, 14);
    self.statusTitleLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.statusTitleLabel.textColor = [NSColor colorWithWhite:0.42 alpha:0.90];
    self.statusTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.statusGlass.contentView addSubview:self.statusTitleLabel];

    self.statusDetailLabel = [NSTextField labelWithString:@""];
    self.statusDetailLabel.frame = NSMakeRect(20, 10, statusGlassSize.width - 80, 22);
    self.statusDetailLabel.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    self.statusDetailLabel.textColor = [NSColor colorWithWhite:0.12 alpha:0.96];
    self.statusDetailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.statusGlass.contentView addSubview:self.statusDetailLabel];

    self.statusIconButton = [[CCPetsStatusClickButton alloc] initWithFrame:NSMakeRect(
        statusGlassSize.width - 48, 12, 34, 34)];
    self.statusIconButton.bordered = NO;
    self.statusIconButton.imagePosition = NSImageOnly;
    self.statusIconButton.wantsLayer = YES;
    self.statusIconButton.layer.cornerRadius = 17;
    self.statusIconButton.layer.masksToBounds = YES;
    self.statusIconButton.toolTip = L(@"Recent Agent sessions and CC Bridge messages");
    self.statusIconButton.target = self;
    self.statusIconButton.action = @selector(showAgentSessionsMenu:);
    [self.statusGlass.contentView addSubview:self.statusIconButton];
    // 原生玻璃自带阴影，再叠手工阴影会糊成两层。
    self.statusShadowView.hidden = self.statusGlass.usesLiquidGlass;
    [statusRoot addSubview:self.statusGlass];
    [self applyBubbleTextStyle];
    CCPetsStatusClickButton *statusClick = [[CCPetsStatusClickButton alloc]
        initWithFrame:NSMakeRect(6, 6, statusGlassSize.width - 56, statusGlassSize.height)];
    statusClick.bordered = NO;
    statusClick.transparent = YES;
    statusClick.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    statusClick.title = @"";
    statusClick.toolTip = L(@"Go back to the Agent's terminal");
    statusClick.target = self;
    statusClick.action = @selector(focusLatestAgentTerminal:);
    self.statusClickButton = statusClick;
    [statusRoot addSubview:statusClick];
    // 角标挂在 statusRoot 而不是玻璃内容里：玻璃卡片会按胶囊形状裁切，
    // 右上角正好落在圆角外面，放进去会被裁掉一半。
    CCPetsApprovalBadgeView *badge = [[CCPetsApprovalBadgeView alloc]
        initWithFrame:NSMakeRect(0, 0, PetApprovalBadgeSize, PetApprovalBadgeSize)];
    badge.hidden = YES;
    self.approvalBadgeView = badge;
    [statusRoot addSubview:badge];
    // CC Bridge 消息角标压在图标右下角，与右上角的审批角标错开。点击同样穿透到图标，
    // 打开的会话菜单里列出最近的跨会话消息。
    CCPetsApprovalBadgeView *bridgeBadge = [[CCPetsApprovalBadgeView alloc]
        initWithFrame:NSMakeRect(0, 0, PetApprovalBadgeSize, PetApprovalBadgeSize)];
    bridgeBadge.hidden = YES;
    bridgeBadge.fillColor = [NSColor colorWithRed:0.20 green:0.47 blue:0.90 alpha:1];
    self.bridgeBadgeView = bridgeBadge;
    [statusRoot addSubview:bridgeBadge];
    [self layoutApprovalBadge];
    self.statusPanel.contentView = statusRoot;

    NSSize quotaSize = NSMakeSize(QuotaLogicalWidth * QuotaScale, QuotaLogicalHeight * QuotaScale);
    self.quotaPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, quotaSize.width, quotaSize.height)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    self.quotaPanel.opaque = NO;
    self.quotaPanel.backgroundColor = NSColor.clearColor;
    self.quotaPanel.hasShadow = YES;
    self.quotaPanel.acceptsMouseMovedEvents = YES;
    self.quotaPanel.ignoresMouseEvents = NO;
    self.quotaPanel.level = NSFloatingWindowLevel;
    self.quotaPanel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.quotaPanel.hidesOnDeactivate = NO;
    NSView *quotaRoot = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, quotaSize.width, quotaSize.height)];
    self.quotaGlass = [[CCPetsGlassView alloc] initWithFrame:quotaRoot.bounds
        material:NSVisualEffectMaterialUnderWindowBackground
        appearance:NSAppearanceNameDarkAqua cornerRadius:13];
    self.quotaGlass.usesWidgetGlass = YES;
    [quotaRoot addSubview:self.quotaGlass];
    self.quotaView = [[QuotaDashboardView alloc] initWithFrame:NSMakeRect(0, 0, quotaSize.width, quotaSize.height)];
    self.quotaView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.quotaView.usesLiquidGlass = self.quotaGlass.usesLiquidGlass;
    self.quotaView.cardScrimAlpha = CCPetsGlassCardScrimAlpha();
    [self applySystemMetricPreferences];
    [self applyUsageDisplayModePreferences];
    NSMutableDictionary *logoByProvider = [NSMutableDictionary dictionary];
    for (CCPetsProviderDescriptor *provider in CCPetsProviderDescriptors()) {
        NSImage *logo = OfficialAppIcon(provider.logoBundleIdentifier, provider.logoResourceName);
        if (logo) logoByProvider[provider.name] = logo;
    }
    self.quotaView.logoByProvider = logoByProvider;
    self.quotaView.hoverChanged = ^(BOOL hovering) {
        weakSelf.dashboardHovering = hovering;
        if (!hovering) [weakSelf scheduleQuotaDashboardHide];
    };
    self.quotaView.layoutChanged = ^{ [weakSelf resizeQuotaDashboard]; };
    [self.quotaGlass.contentView addSubview:self.quotaView];
    self.quotaPanel.contentView = quotaRoot;
    // 先探测再第一次显示：否则面板会先按两张卡的高度弹出来再收缩一下。
    [self refreshDetectedProviders];

    NSScreen *screen = NSScreen.mainScreen;
    NSRect visible = screen.visibleFrame;
    [self applyPetSizePreference];
    size = self.panel.frame.size;
    [self.panel setFrameOrigin:NSMakePoint(NSMaxX(visible) - size.width - 24, NSMinY(visible) + 18)];
    // 按显示位置决定桌宠窗口和菜单栏图标谁出现。
    [self applyDisplayMode];
    self.usageMonitor = [CCPetsUsageMonitor new];
    self.systemMonitor = [CCPetsSystemMonitor new];
    self.agentEventPartialLine = [NSMutableData data];
    self.pendingApprovalRecords = [NSMutableDictionary dictionary];
    self.stallNotifiedSessionKeys = [NSMutableSet set];
    self.usageMonitor.changeHandler = ^(NSDictionary<NSString *, NSDictionary *> *usageByProvider) {
        weakSelf.quotaView.profiles = weakSelf.usageMonitor.profiles;
        weakSelf.quotaView.profileUsages = weakSelf.usageMonitor.profileUsages;
        [weakSelf applyUsageByProvider:usageByProvider];
        [weakSelf considerQuotaSpeech];
    };
    [self.usageMonitor start];
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--preview-dashboard"]) {
        self.pocketHovering = YES;
        [self showQuotaDashboard];
    }
    [self rescheduleUsageTimer];
    [self refreshClientLifecycle:nil];
    NSTimer *lifecycleTimer = [NSTimer scheduledTimerWithTimeInterval:ClientLifecycleInterval
        target:self selector:@selector(refreshClientLifecycle:) userInfo:nil repeats:YES];
    lifecycleTimer.tolerance = ClientLifecycleInterval * 0.3;
    [self startAgentEventReader];
    NSTimer *readerTimer = [NSTimer scheduledTimerWithTimeInterval:AgentEventReaderCheckInterval
        target:self selector:@selector(ensureAgentEventReader:) userInfo:nil repeats:YES];
    readerTimer.tolerance = AgentEventReaderCheckInterval * 0.3;
    // 启动前的消息不算"未读"：角标只提示桌宠运行期间新发生的跨会话往来。通知同理。
    self.bridgeSeenAt = NSDate.date.timeIntervalSince1970;
    self.bridgeNotifiedAt = self.bridgeSeenAt;
    [self refreshBridgeState:nil];
    NSTimer *bridgeTimer = [NSTimer scheduledTimerWithTimeInterval:BridgeRefreshInterval
        target:self selector:@selector(refreshBridgeState:) userInfo:nil repeats:YES];
    bridgeTimer.tolerance = BridgeRefreshInterval * 0.3;
    // 这里刻意不使用 occlusionState / NSWindowDidChangeOcclusionStateNotification：
    // 桌宠是置顶的（NSFloatingWindowLevel + FullScreenAuxiliary），全屏应用也压不住它，
    // 所以“被遮挡”几乎不会真实发生，收益接近零；而实测中 occlusionState 会在
    // Space / 全屏过渡期间报出长达十几秒的“不可见”，那会把一只用户正看着的桌宠冻在
    // 某一帧上。显示器睡眠则是无歧义的信号：屏幕灭了，桌宠必定不可见。
    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspaceCenter addObserver:self selector:@selector(screensDidSleep:)
        name:NSWorkspaceScreensDidSleepNotification object:nil];
    [workspaceCenter addObserver:self selector:@selector(screensDidWake:)
        name:NSWorkspaceScreensDidWakeNotification object:nil];
    // 启动先让界面和事件流就位，再联网检查更新，别和启动抢时间。
    [self performSelector:@selector(silentCheckForUpdate) withObject:nil afterDelay:5.0];
    if (self.launchWindowPage) {
        [CCPetsMainWindowController presentPage:self.launchWindowPage.length > 0 ? self.launchWindowPage : nil];
    }
}
// CLI 启动时桌宠若已在运行，`open -g` 不会重新启动它，只会发一个 reopen 事件过来。
// 借这个时机同样静默检查一次更新（silentCheckForUpdate 自己做节流）。
//
// 主窗口最小化后点 Dock 图标，来的也是 reopen。要把窗口恢复出来，但不能对 `open -g` 这么做：
// 每开一个终端都会发一次，窗口会被反复弹出来。两者的区别是点 Dock 会激活 App、`open -g` 不会，
// 所以等到下一轮 runloop（激活已经完成）再看 App 是否在前台。返回 NO：系统默认的处理会去开
// "新窗口"，桌宠没有那种窗口。
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    [self silentCheckForUpdate];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (NSApp.isActive) [CCPetsMainWindowController restoreFromDock];
    });
    return NO;
}
- (void)screensDidSleep:(NSNotification *)notification {
    [self.petView setAnimationSuspended:YES];
}
- (void)screensDidWake:(NSNotification *)notification {
    // 「仅菜单栏」时宠物藏着，醒来也别恢复逐帧动画。
    if ([self petVisible]) [self.petView setAnimationSuspended:NO];
}
- (void)petWindowDidMove:(NSNotification *)notification {
    if (self.quotaPanel.isVisible) [self positionQuotaDashboard];
    if (self.statusPanel.isVisible) [self positionAgentStatus];
    if (self.speechPanel.isVisible) [self positionSpeechPanel];
}
- (void)applicationWillTerminate:(NSNotification *)notification {
    [self stopManagedSlackAdapter];
    [self.usageMonitor stop];
    [self.systemMetricsTimer invalidate];
    self.systemMetricsTimer = nil;
    if (self.agentEventSource) {
        dispatch_source_cancel(self.agentEventSource);
        self.agentEventSource = nil;
    }
}
@end
