// AppDelegate 按功能拆成多个 category（CCPetsAppDelegate+<模块>.m），这个头文件是它们之间的私有约定：
// 共享常量、共用的小控件类，以及跨文件调用的方法声明。只给 AppDelegate 自己的实现文件 import。
#import "CCPetsAppDelegate.h"
#import "CCPetsPaths.h"
#import "CCPetsL10n.h"
#import "CCPetsVersion.h"
#import "CCPetsEvents.h"
#import "CCPetsQuotaHistory.h"
#import "CCPetsImageLoader.h"
#import "CCPetsPetSize.h"
#import "CCPetsPreferences.h"
#import "CCPetsMainWindow.h"
#import "CCPetsWorkbench.h"
#import "CCPetsPhrases.h"
#import "CCPetsPhrasesEditor.h"
#import "CCPetsUsage.h"
#import "CCPetsTerminalFocus.h"
#import "MenuChoiceRow.h"
#import "CCPetsGlassMenu.h"
#import "CCPetsBridge.h"
#import "CCPetsBridgeStore.h"
#import "CCPetsProfiles.h"
#import "MenuToggleSwitch.h"
#import "CCPetsStatusItem.h"
#import "CCPetsCourier.h"
#import <UserNotifications/UserNotifications.h>
#import <signal.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <sys/sysctl.h>
#import <stdlib.h>

// 同时识别原地改写和原子替换。nil 代表读取失败，调用方不得命中旧缓存。
static inline NSArray *CCPetsFileRevision(NSString *path) {
    struct stat info;
    if (stat(path.fileSystemRepresentation, &info) != 0)
        return errno == ENOENT ? @[] : nil;
    return @[@(info.st_dev), @(info.st_ino), @(info.st_size),
        @(info.st_mtimespec.tv_sec), @(info.st_mtimespec.tv_nsec)];
}

static const NSTimeInterval PendingApprovalTTL = 24 * 60 * 60;
static const NSUInteger PendingApprovalLimit = 100;
static const NSUInteger AgentSessionRecordLimit = 20;
static const NSUInteger AgentSessionMenuLimit = 8;
static const CGFloat PetApprovalBadgeSize = 17.0;
static const CGFloat PetUpdateBadgeSize = 24.0;
// 文件事件不可用时走原维护时钟，正常情况下每 30 秒重新核对一次。
static const NSTimeInterval StateReconcileInterval = 30.0;
static const NSTimeInterval BridgeRecentWindow = 30 * 60;
// 有信使时，消息在信箱里停留超过这么久才算积压。
static const NSTimeInterval BridgePendingGrace = 3;
static const NSUInteger BridgeMenuDeliveryLimit = 5;
static const unsigned long long UpdateLogSizeLimit = 1024 * 1024;
static NSString *const CCPetsRepositorySlug = @"Sunnyshinnny776/cc-pets";
// 更新弹窗里最多列几条说明、每条最多几个字符；多出来的条目用一行「…」代替。
static const NSUInteger UpdateHighlightLimit = 3;
static const NSUInteger UpdateHighlightMaxLength = 50;
// CLI 每开一个终端都会 open 一次桌宠，这个间隔内不重复联网检查。
static const NSTimeInterval UpdateSilentCheckInterval = 10 * 60;
// 启动时的更新气泡比普通碎碎念停得久，给用户留出点它的时间。
static const NSTimeInterval UpdateBubbleDwell = 30.0;
// 碎碎念开着时，每次够条件说话有一半机会换成更新提醒；提醒气泡停得比闲话久一点，来得及点。
static const uint32_t UpdateReminderSharePercent = 50;
static const NSTimeInterval UpdateReminderDwell = 8.0;
static NSString *const PetInteractionPhrasesV1MigratedKey =
    @"CCPetsInteractionPhrasesV1Migrated";

// 全量聚合是同步的主线程活儿（本机实测数十毫秒，会话目录越大越久），而面板恰好由"鼠标
// 停在口袋上"触发——那正是用户可能马上按下并拖动的时刻。事件被这几十毫秒挡住，mouseDown
// 和 mouseDragged 就会成批迟到，手感上像是"鼠标走远了宠物才跟上"。
// 因此：左键按着的时候不刷（拖动期间没人看数字），刚刷过的也不重刷（进出热区会反复触发）。
static const NSTimeInterval UsageRefreshCoalesceWindow = 2.0;
// 气泡停留时长。
static const NSTimeInterval PetSpeechDwell = 4.5;
// 气泡与状态卡的本体高度。
//
// 不要再加尾巴（三角、锥形、思考圆点都试过）：药丸的圆角等于高度一半，整条边都是弧，
// 尾巴只能从弧上长出来，怎么调都像贴上去的；换成圆角矩形能配尾巴，但那要放弃
// layer.cornerRadius + kCACornerCurveContinuous 改用位图 maskImage 裁形，
// squircle 和 GPU 端矢量裁切的质感一起丢了，得不偿失。
// 结论：保持药丸 + 原生圆角，靠贴近宠物来表达归属。
static const CGFloat PetSpeechBodyHeight = CCPetsSpeechBubbleHeight;
static const CGFloat PetStatusBodyHeight = 58.0;
// 副行没东西可显示时的高度，只放得下标题一行。
static const CGFloat PetStatusSingleLineHeight = 40.0;

// 碎碎念的话痨程度。四道闸（每小时预算 / 两句间隔 / 静默门槛 / 出话概率）本来是
// 四个互相牵制的常数，单独调任何一个都不会真的变频繁——比如把冷却调到 0，
// 每小时 4 句的预算照样卡死。所以对用户只暴露一个档位，四个值一起走。
//
// normal 档就是改造前的原值，默认不变。
typedef struct {
    NSInteger hourlyBudget;
    NSTimeInterval cooldown;
    NSTimeInterval quietSeconds;    // 距上一次 agent 事件多久才算"没人打扰"
    uint32_t idleChancePercent;     // 每次判定（≤30 秒一次）的出话概率
} PetSpeechRate;

static const PetSpeechRate PetSpeechRateLow    = {2,  480.0, 300.0, 15};
static const PetSpeechRate PetSpeechRateNormal = {4,  240.0, 180.0, 25};
static const PetSpeechRate PetSpeechRateHigh   = {8,  120.0,  90.0, 45};
static const PetSpeechRate PetSpeechRateChatty = {20,  45.0,  45.0, 70};

// 档位写进 defaults 的值。字符串而不是整数：以后加档、调顺序都不会让老配置错位。
extern NSString *const PetSpeechFrequencyKey;
static NSString *const PetSpeechFrequencyLow = @"low";
static NSString *const PetSpeechFrequencyNormal = @"normal";
static NSString *const PetSpeechFrequencyHigh = @"high";
static NSString *const PetSpeechFrequencyChatty = @"chatty";

// 卡片和气泡都按文案实际宽度伸缩。固定宽度下"收工！"和"到处翻资料呢。"占一样长的条，
// 前者会拖着一大截空白，看着像没加载完。
// 用控件自己的 fittingSize 量，不要用 sizeWithAttributes:。
// NSTextField 的 cell 有一点内部留白，纯按字符串量出来的宽度会比控件真正需要的小几个点，
// 结果就是明明算着"刚好够"，显示出来最后一两个字变成省略号。
// Antigravity CLI 与 App 的会话都登记在 CC Bridge，存活判断可以共用 Bridge 会话表。
static inline BOOL IsAntigravitySessionRecord(NSDictionary *record) {
    id provider = record[@"provider"];
    return [provider isEqual:CCBridgeAntigravityProvider] || [provider isEqual:CCBridgeAntigravityAppProvider];
}
static inline CGFloat PetMeasuredLabelWidth(NSTextField *label) {
    if (label.stringValue.length == 0) return 0;
    return ceil(label.fittingSize.width) + 2;
}

// 窗口的 contentView 由 AppKit 管理尺寸，不能直接拿它的 bounds 做缩放。
// 外壳保持窗口坐标，内部视图独立保留逻辑坐标，统一缩放绘制和命中区域。
@interface CCPetsBubbleContainerView : NSView
@end

static inline void PetResizeBubblePanel(NSPanel *panel, NSSize logicalSize) {
    if (!panel) return;
    CGFloat scale = CCPetsBubbleScalePreference();
    NSSize size = NSMakeSize(logicalSize.width * scale, logicalSize.height * scale);
    NSView *container = panel.contentView;
    NSView *root;
    if ([container isKindOfClass:CCPetsBubbleContainerView.class]) {
        root = container.subviews.firstObject;
    } else {
        root = container;
        container = [[CCPetsBubbleContainerView alloc] initWithFrame:root.frame];
        container.autoresizesSubviews = NO;
        panel.contentView = container;
        [container addSubview:root];
    }
    root.autoresizingMask = NSViewNotSizable;
    root.autoresizesSubviews = NO;
    [panel setContentSize:size];
    root.frame = NSMakeRect(0, 0, size.width, size.height);
    root.bounds = NSMakeRect(0, 0, logicalSize.width, logicalSize.height);
    root.needsDisplay = YES;
}

@interface CCPetsStatusClickButton : NSButton
@end

// 待审批角标。等审批的会话按定义是停住不动的，它的时间戳只会越来越旧——状态卡
// 正文永远显示最新事件，会话列表又按时间倒序，两边都会把最该处理的那条推到看
// 不见的地方。角标把这个数字单独拎出来常驻。
@interface CCPetsApprovalBadgeView : NSView
@property(nonatomic) NSUInteger count;
// 默认审批红；CC Bridge 消息角标复用同一个视图，换成蓝色 / 橙色。
@property(nonatomic) NSColor *fillColor;
@end

// 主窗口侧边栏的宠物名片从这里取数据，见 CCPetsMainWindow.h。
@interface AppDelegate () <CCPetsPetCardSource>
- (NSString *)applicationSupportDirectory;
- (void)notePetCardChanged;
- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message;
- (void)installMainMenu;
- (void)openMainWindow:(id)sender;
- (void)applicationDidFinishLaunching:(NSNotification *)notification;
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag;
- (void)screensDidSleep:(NSNotification *)notification;
- (void)screensDidWake:(NSNotification *)notification;
- (void)petWindowDidMove:(NSNotification *)notification;
- (void)applicationWillTerminate:(NSNotification *)notification;
@end

// 右键菜单里的各项设置开关。setXxx: / toggleXxx: 是菜单控件的 action；updateXxx: 不依赖
// 控件，写设置并让界面生效，主窗口设置页直接调用。
@interface AppDelegate (Settings)
- (void)updatePetScale:(double)scale;
- (void)updateSystemMetric:(NSString *)key enabled:(BOOL)enabled;
- (void)updateUsageDisplayMode:(NSString *)mode forKey:(NSString *)key;
- (void)updateUsageDisplayMode:(NSString *)mode forProfileID:(NSString *)profileID;
- (void)updateImportCodexPets:(BOOL)enabled;
- (void)updatePanelTheme:(NSString *)theme;
- (void)updateGlassDimLevel:(NSNumber *)level;
- (void)updateSpeechEnabled:(BOOL)enabled;
- (void)updatePetInteractionEnabled:(BOOL)enabled;
- (void)updatePetInteractionValue:(NSNumber *)value forKey:(NSString *)key;
- (void)updateSpeechFrequency:(NSString *)value;
- (void)updatePhrasesSource:(NSString *)source;
- (void)updateNotification:(NSString *)key enabled:(BOOL)enabled
    completion:(void (^)(BOOL enabled))completion;
- (void)applyPetSizePreference;
- (void)setPetSizeFromSlider:(NSSlider *)sender;
- (void)setUsageDisplayModeFromControl:(NSButton *)sender;
- (void)applySystemMetricPreferences;
- (void)applyUsageDisplayModePreferences;
- (NSArray<NSString *> *)quotaCardOrderForSettings;
- (void)updateQuotaCardOrder:(NSArray<NSString *> *)order;
- (void)showImportedCodexPetsAlert:(NSUInteger)imported;
- (void)setPanelTheme:(MenuChoiceRowView *)sender;
- (void)applyBubbleTextStyle;
- (void)setGlassDimLevel:(MenuChoiceRowView *)sender;
- (void)editPhrasesFile:(id)sender;
- (void)languageDidChange:(NSNotification *)notification;
@end

// Agent 状态卡、会话列表、审批与卡住提醒、终端回跳、系统通知
@interface AppDelegate (AgentStatus)
- (void)positionAgentStatus;
- (void)showAgentStatusForRecord:(NSDictionary *)record;
- (void)prunePendingApprovalRecords;
- (void)toggleStatusBubbleFromMenu:(NSButton *)sender;
- (void)updateStatusBubbleExpanded:(BOOL)expanded;
- (void)sendNotificationWithTitle:(NSString *)title body:(NSString *)body;
- (void)notifyForRecord:(NSDictionary *)record;
- (NSString *)statusTextForState:(NSString *)state tool:(NSString *)tool;
- (NSString *)petVoiceTagForState:(NSString *)state tool:(NSString *)tool;
- (NSString *)statusDetailForState:(NSString *)state tool:(NSString *)tool;
- (NSColor *)statusColorForState:(NSString *)state;
- (NSString *)statusSymbolForState:(NSString *)state;
- (void)hideAgentStatusIfClientGone;
- (void)hideAgentStatus;
- (void)presentPendingApprovalRecord:(NSDictionary *)record;
- (BOOL)isTrailingRecord:(NSDictionary *)record afterState:(NSString *)state;
- (void)applyStatusPresentationForState:(NSString *)state provider:(NSString *)provider
    tool:(NSString *)tool;
- (void)enterIdleStatus;
- (void)showAgentStatusForRecord:(NSDictionary *)record notify:(BOOL)shouldNotify;
- (NSString *)approvalKeyForRecord:(NSDictionary *)record;
- (void)displayAgentRecord:(NSDictionary *)record notify:(BOOL)shouldNotify;
- (NSString *)agentSessionKeyForRecord:(NSDictionary *)record;
- (NSString *)onlineAgentSessionKeyForRecord:(NSDictionary *)record;
- (NSString *)statusIdentityForRecord:(NSDictionary *)record;
- (NSNumber *)desktopSessionPersistenceForRecord:(NSDictionary *)record;
- (void)finishAgentSessionPresentation:(NSDictionary *)record;
- (BOOL)isAgentSessionRecordLive:(NSDictionary *)record;
- (void)pruneOfflineAgentSessionRecords;
- (void)trackAgentSessionRecord:(NSDictionary *)record;
- (BOOL)isApprovalSessionRecord:(NSDictionary *)record;
- (NSArray<NSDictionary *> *)pendingApprovalSessionRecords;
- (NSTimeInterval)stallIntervalForState:(NSString *)state;
- (void)checkStalledAgentSessions;
- (void)presentStalledRecord:(NSDictionary *)record;
- (void)layoutApprovalBadge;
- (void)refreshApprovalBadge;
- (void)refreshApprovalBadgeIfChanged;
- (NSArray<NSDictionary *> *)recentAgentSessionRecords;
- (NSString *)terminalNameForTarget:(NSDictionary *)target;
- (void)focusAgentSessionRecord:(NSMenuItem *)sender;
- (void)showAgentSessionsMenu:(NSButton *)sender;
- (void)popUpAgentSessionsMenu:(NSMenu *)menu from:(NSButton *)sender;
- (BOOL)focusLatestAgentTerminal;
- (void)focusLatestAgentTerminal:(id)sender;
- (void)resizeStatusCardToFitText;
@end

// CC Bridge 开关、消息角标与菜单
@interface AppDelegate (Bridge)
- (void)runBridgeCommand:(NSArray<NSString *> *)arguments sender:(NSButton *)sender
    successMessage:(NSString *)successMessage;
- (BOOL)currentBridgeStateForSwitch:(NSButton *)sender;
- (void)syncBridgeSwitch:(NSButton *)sender;
- (BOOL)targetBridgeStateForSwitch:(NSButton *)sender;
- (NSString *)bridgeApprovalGroupForTag:(NSInteger)tag;
- (void)toggleBridgeEnabled:(NSButton *)sender;
- (void)toggleBridgeApproval:(NSButton *)sender;
- (void)toggleBridgeWake:(NSButton *)sender;
- (void)toggleBridgeEditGuard:(NSButton *)sender;
- (void)toggleBridgeTabTitle:(NSButton *)sender;
- (void)toggleBridgeBadge:(NSButton *)sender;
- (void)updateBridgeBadgeEnabled:(BOOL)enabled;
- (void)toggleBridgeNotification:(NSButton *)sender;
- (void)refreshBridgeState:(NSTimer *)timer;
- (void)stopManagedSlackAdapter;
- (void)notifyNewBridgeDeliveries;
- (void)refreshBridgeBadge;
- (NSString *)bridgeSessionIdForRecord:(NSDictionary *)record;
- (NSDictionary *)bridgeSessionEntryForRecord:(NSDictionary *)record;
- (NSDictionary *)focusTargetForRecord:(NSDictionary *)record;
- (NSDictionary *)terminalTargetForBridgeSession:(NSString *)sessionId;
- (void)focusBridgeSession:(NSMenuItem *)sender;
- (void)addBridgeItemsToMenu:(NSMenu *)menu deliveries:(NSArray<NSDictionary *> *)deliveries
    pending:(NSDictionary<NSString *, NSNumber *> *)pending;
@end

// 跨会话消息的小信使。
@interface AppDelegate (Courier)
- (BOOL)courierAvailable;
- (void)deliverMessengerLetters:(NSArray<NSDictionary *> *)deliveries landed:(dispatch_block_t)landed;
- (void)toggleBridgeCourier:(NSButton *)sender;
@end

// 显示位置：桌宠窗口与菜单栏图标的显隐。「仅菜单栏」时桌宠和它的浮层（状态卡、气泡、
// 悬停面板）都不出现，状态机照常运行，供菜单栏和系统通知使用。
@interface AppDelegate (MenuBar)
- (BOOL)petVisible;
- (void)applyDisplayMode;
- (void)updateDisplayMode:(NSString *)mode;
- (void)updateMenuBarShowsPercent:(BOOL)enabled;
@end

// 用户显式添加、修复或移除 Claude/Codex Home。
@interface AppDelegate (Profiles)
- (void)addClaudeProfile:(id)sender;
- (void)addCodexProfile:(id)sender;
- (void)addAntigravityProfile:(id)sender;
- (void)repairAgentProfile:(NSMenuItem *)sender;
- (void)renameAgentProfile:(NSMenuItem *)sender;
- (void)relocateAgentProfile:(NSMenuItem *)sender;
- (void)removeAgentProfile:(NSMenuItem *)sender;
- (void)chooseProfileHomeForProvider:(NSString *)provider;
- (void)runProfileCommand:(NSArray<NSString *> *)arguments
    title:(NSString *)title completionMessage:(NSString *)completionMessage;
@end

// 主窗口工作台几页的数据快照，见 CCPetsWorkbench.h。
@interface AppDelegate (Workbench)
- (NSArray<NSDictionary *> *)workbenchSessions;
- (NSDictionary *)workbenchMessages;
- (NSArray<NSDictionary *> *)workbenchQuotas;
- (void)focusWorkbenchSessionWithID:(NSString *)sessionID;
- (void)focusBridgeSessionWithID:(NSString *)sessionID;
- (void)markWorkbenchMessagesSeen;
@end

// 宠物素材发现、切换与删除
@interface AppDelegate (Pets)
- (void)switchPetToID:(NSString *)petID;
- (NSArray<NSDictionary *> *)petPickerOptions;
- (NSString *)currentPetID;
- (BOOL)deletePetWithID:(NSString *)petID;
- (NSDictionary *)petManifestInDirectory:(NSString *)directory;
- (NSInteger)spriteVersionInDirectory:(NSString *)directory fallbackDirectory:(NSString *)fallbackDirectory;
- (NSInteger)spriteRowCountForVersion:(NSInteger)version;
- (NSString *)spritePathInDirectory:(NSString *)directory;
- (NSArray<NSString *> *)petDirectoryNamesAtPath:(NSString *)root;
- (NSArray<NSDictionary *> *)discoverPetOptions;
- (NSDate *)petOptionsStamp;
- (void)invalidatePetOptionsCache;
- (NSArray<NSDictionary *> *)petOptions;
- (NSDictionary *)petOptionWithID:(NSString *)petID inOptions:(NSArray<NSDictionary *> *)options;
- (NSArray<NSDictionary *> *)waitForPetOptions;
@end

// 额度面板、用量刷新与系统指标
@interface AppDelegate (Quota)
- (void)updatePocketHover:(BOOL)hovering;
- (void)showQuotaDashboard;
- (void)hideQuotaDashboard;
- (void)positionQuotaDashboard;
- (void)scheduleQuotaDashboardHide;
- (void)hideQuotaDashboardIfNeeded;
- (void)refreshUsage:(id)sender;
- (void)applyUsageByProvider:(NSDictionary<NSString *, NSDictionary *> *)usageByProvider;
- (void)rescheduleUsageTimer;
- (BOOL)shouldRefreshUsageForDashboard;
- (BOOL)hasEnabledSystemMetric;
- (void)refreshSystemMetrics:(id)sender;
- (void)updateSystemMetricsTimer;
- (void)startQuotaClock;
- (void)tickQuotaClock:(id)sender;
- (void)updateQuotaLiveState;
- (void)resizeQuotaDashboard;
- (void)refreshDetectedProviders;
@end

// agent 事件流读取与客户端存活检测
@interface AppDelegate (AgentEvents)
- (void)prepareAgentEventReader;
- (void)consumeAgentEventData:(NSData *)data;
- (void)processAgentEventData:(NSData *)data ignoreFirstPartial:(BOOL)ignoreFirstPartial recentOnly:(BOOL)recentOnly;
- (void)readNewAgentEvents;
- (void)startAgentEventReader;
- (void)ensureAgentEventReader:(id)sender;
- (void)refreshClientLifecycle:(id)sender;
- (void)maintainClientLifecycle:(NSTimer *)timer;
@end

// 说话气泡与碎碎念
@interface AppDelegate (Speech)
- (BOOL)speechEnabled;
- (PetSpeechRate)speechRate;
- (NSTimeInterval)speechCooldownSeconds;
- (NSInteger)speechHourlyBudget;
- (BOOL)agentBusyForSpeech;
- (BOOL)canSpeakNow;
- (NSDictionary<NSString *, NSString *> *)speechSlots;
- (NSDictionary<NSString *, NSString *> *)speechSlotsWithTool:(NSString *)tool;
- (NSInteger)remainingFiveHourQuotaPercent;
- (NSString *)fiveHourResetTimeText;
- (void)considerQuotaSpeech;
- (void)buildSpeechPanelIfNeeded;
- (void)positionSpeechPanel;
- (void)speakWithTag:(NSString *)tag;
- (void)presentSpeechText:(NSString *)text;
- (NSString *)sampleSpeechLine;
- (void)restoreStatusDetail;
- (void)showSpeechBubbleWithText:(NSString *)text;
- (void)showSpeechBubbleWithText:(NSString *)text dwell:(NSTimeInterval)dwell;
- (void)consumeSpeechDebugTrigger;
- (void)hideSpeechBubble;
- (void)considerIdleSpeech;
- (void)considerSpeechForRecord:(NSDictionary *)record;
- (void)resizeSpeechBubbleToFitText;
@end

// 检查更新、自动更新、更新气泡 / 角标 / 弹窗，以及「关于」
@interface AppDelegate (Update)
- (NSDictionary *)updaterConfiguration;
- (BOOL)restartAfterUpdateToVersion:(NSString *)version configuration:(NSDictionary *)configuration;
- (void)startUpdateToVersion:(NSString *)version;
- (void)retryUpdate:(NSArray *)context;
- (void)startUpdateToVersion:(NSString *)version attempt:(NSInteger)attempt;
- (void)showAboutPanel:(id)sender;
- (void)fetchLatestReleaseWithCompletion:(void (^)(NSString *version, NSString *notes,
    NSString *errorMessage))completion;
- (void)fetchReleaseNotesForVersion:(NSString *)version sourceIndex:(NSUInteger)index
    completion:(void (^)(NSString *body))completion;
- (void)checkForUpdates:(id)sender;
- (void)showPendingUpdate:(id)sender;
- (void)silentCheckForUpdate;
- (void)rememberPendingUpdate:(NSString *)version notes:(NSString *)notes;
- (void)refreshUpdateBadge;
- (void)clearPendingUpdate;
- (NSView *)updateHighlightsAccessoryView:(NSArray<NSString *> *)highlights truncated:(BOOL)truncated;
- (void)showUpdateDialog;
- (BOOL)validateMenuItem:(NSMenuItem *)menuItem;
- (void)applyUpdateBadgeStyle;
- (void)showUpdateBubble;
- (NSString *)updateReminderText;
- (void)showUpdateBubbleWithText:(NSString *)text dwell:(NSTimeInterval)dwell;
- (void)updateBubbleClicked:(id)sender;
@end
