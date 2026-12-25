#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import "PetView.h"
#import "QuotaDashboardView.h"
#import "CCPetsUsageMonitor.h"
#import "CCPetsSystemMonitor.h"
#import "CCPetsGlassView.h"

@class CCPetsStatusItemController;
@class CCPetsBridgeMonitor, CCPetsClientMonitor;
@class CCPetsCourier;

@interface AppDelegate : NSObject <NSApplicationDelegate>
@property NSPanel *panel;
@property NSPanel *quotaPanel;
// 说话气泡。懒创建：用户不开启说话功能就永远不存在这个窗口。
@property NSPanel *speechPanel;
@property NSTextField *speechLabel;
@property CCPetsGlassView *speechGlass;
// 预算制：这一小时说过几句、以及冷却到什么时候。
@property NSMutableArray<NSNumber *> *speechTimestamps;
@property NSTimeInterval speechCooldownUntil;
@property NSTimeInterval lastIdleSpeechCheck;
@property NSTimeInterval lastAgentEventAt;
// 上一次选中的状态标签与文案。同状态的连串事件里保持不变，避免副行闪烁。
@property(copy) NSString *lastPetVoiceTag;
@property(copy) NSString *lastPetVoiceText;
@property NSTimeInterval sessionStartedAt;
@property NSInteger consecutiveFailures;
// 最近一次 agent 事件的工具名，供 {toolName} 槽位使用。
@property(copy) NSString *lastSpeechTool;
// 上次播报额度时剩余百分比落在哪一档。只在向下穿档时说，不是"低于阈值就一直说"。
@property NSMutableDictionary<NSString *, NSDictionary *> *quotaSpeechStates;
@property NSMutableOrderedSet<NSString *> *pendingQuotaSpeechProfileIDs;
@property NSPanel *statusPanel;
@property CCPetsGlassView *statusGlass;
@property CCPetsGlassView *quotaGlass;
// 卡片要随文案长度伸缩，阴影层得跟着一起改，所以不能再是个局部变量。
@property NSView *statusShadowView;
@property NSTextField *statusTitleLabel;
@property NSTextField *statusDetailLabel;
@property NSButton *statusIconButton;
@property NSButton *statusClickButton;
// 圆形状态图标右上角的待审批角标。状态卡正文永远跟着最新事件走，角标负责让
// "还有几个会话在等你确认"始终留在视线里。
@property NSView *approvalBadgeView;
// CC Bridge 消息角标（图标右下角）与其数据：会话名、最近送达、信箱积压。
// bridgeSeenAt 之后送达的消息算"未读"，打开会话菜单即更新。
@property NSView *bridgeBadgeView;
@property NSTimeInterval bridgeSeenAt;
@property NSDictionary<NSString *, NSDictionary *> *bridgeSessions;
@property NSArray<NSDictionary *> *bridgeRecentDeliveries;
@property NSArray<NSDictionary *> *bridgeDeliveryCache;
@property NSDate *bridgeSentStamp;
@property NSDictionary<NSString *, NSNumber *> *bridgePendingCounts;
@property CCPetsBridgeMonitor *bridgeMonitor;
@property NSTimeInterval bridgeReconcileAt;
// 菜单开关触发的 cc-pets bridge 命令正在执行时为 YES，期间忽略新的切换，避免并发改配置。
@property BOOL bridgeCommandRunning;
@property NSTask *managedSlackTask;
@property NSArray *slackConfigRevision;
@property NSDictionary *slackConfiguration;
@property BOOL slackAutoStart;
@property NSTimeInterval slackRetryAt;
// 手动 Agent Home 适配任务与其非阻塞进度窗口。
@property BOOL profileCommandRunning;
@property NSTask *profileTask;
@property NSWindow *profileProgressWindow;
@property NSTextField *profileProgressLabel;
@property NSProgressIndicator *profileProgressIndicator;
// 已为哪个时间点之前的送达发过系统通知。
@property NSTimeInterval bridgeNotifiedAt;
// 信使已把信送到的最后送达时间。更晚的消息还在路上，角标先不算。
@property NSTimeInterval bridgeLandedAt;
// 信箱从空变为有积压的时刻（systemUptime），空时为 0。
@property NSTimeInterval bridgePendingSince;
@property BOOL statusBubbleExpanded;
@property BOOL statusBubbleAbove;
@property BOOL hasAgentStatus;
@property NSInteger liveClientCount;
@property NSString *lastStatusState;
@property NSString *lastStatusProvider;
// 当前卡片所属会话的短标签（目录名.动物）和悬停提示；语言切换、回落待机时重排标题要用。
@property NSString *lastStatusSessionLabel;
@property NSString *lastStatusSessionTooltip;
// lastStatusProvider 是卡片标题（有账号名时显示账号名），不能拿去对 pid 文件里的
// "Claude"/"Codex"；在线判定用原始 provider，判断“是不是同一账号”用 provider|profileId。
@property NSString *lastStatusAgentProvider;
@property NSString *lastStatusIdentity;
@property NSDictionary *lastStatusRecord;
@property NSDictionary *lastTerminalFocusTarget;
@property NSTimeInterval lastStatusTimestamp;
@property NSSet<NSString *> *liveClientProviders;
// 新版包装器在 pid 文件中同时记录 profileId；旧文件没有该行，按 provider 级在线兜底。
@property NSSet<NSString *> *liveClientProfileIDs;
@property NSSet<NSString *> *liveUnscopedClientProviders;
// 包装脚本仍存活的精确 Agent 会话，键为 provider + TTY。
@property NSSet<NSString *> *liveAgentSessionKeys;
@property NSDictionary<NSString *, NSDictionary *> *clientRegistrations;
@property CCPetsClientMonitor *clientMonitor;
@property NSHashTable<NSDictionary *> *lifecycleLiveRecords;
@property NSArray *detectedProfileRevision;
@property NSTimeInterval nextProviderDiscovery;
// 曾由包装器管理的会话身份（包含 session ID），不把复用同一 tty 的新会话认成旧会话。
@property NSMutableSet<NSString *> *managedAgentSessionKeys;
// 每个 provider 最近一次事件的时间。不经包装脚本启动的客户端没有 pid 文件，
// 只能靠"最近还在发事件"证明自己活着。
@property NSMutableDictionary<NSString *, NSNumber *> *providerActivityAt;
@property BOOL hasUnlabeledClient;
@property NSMutableDictionary<NSString *, NSDictionary *> *pendingApprovalRecords;
// 按终端会话保存最后一条 Hook 状态，供状态图标展开最近多会话列表。
@property NSMutableDictionary<NSString *, NSDictionary *> *agentSessionRecords;
// 已经就"卡住"提醒过的会话，元素是会话键 + 该会话当时的时间戳。会话一有新事件
// 时间戳就变，旧元素随之失效，于是下一次卡住还会再提醒一次。
@property NSMutableSet<NSString *> *stallNotifiedSessionKeys;
@property QuotaDashboardView *quotaView;
@property BOOL managedByCLI;
// 启动参数 --open-window [page] 带来的：启动完成后打开主窗口。nil 表示不开；空串表示开上次看的页面。
@property(copy) NSString *launchWindowPage;
@property BOOL pocketHovering;
@property BOOL dashboardHovering;
@property BOOL petDragging;
@property NSString *binaryDirectory;
// 素材列表只在启动时扫一次，之后靠素材目录的 mtime 判断要不要重扫——add/remove 必然改动
// 目录本身，所以打开菜单只需要一次 stat，既不用常驻监听也不用和 CLI 做进程间通信。
@property NSArray<NSDictionary *> *cachedPetOptions;
@property NSDate *cachedPetOptionsStamp;
@property PetView *petView;
// 跨会话消息的小信使，第一次送信时才创建。
@property CCPetsCourier *courier;
@property CCPetsUsageMonitor *usageMonitor;
@property unsigned long long agentEventOffset;
@property NSMutableData *agentEventPartialLine;
@property dispatch_source_t agentEventSource;
@property BOOL agentEventReaderInitialized;
@property BOOL checkingForUpdate;
@property BOOL updating;
@property(copy) NSString *pendingUpdateVersion;
@property(copy) NSString *pendingUpdateNotes;
@property NSTimeInterval lastSilentUpdateCheckAt;
@property BOOL updateBubbleVisible;
@property BOOL updateBubbleDeferred;
@property BOOL updateBubbleSuppressedStatus;
@property BOOL updateReminderSnoozed;
@property NSButton *updateBadgeButton;
@property NSView *updateBadgeView;
@property CCPetsGlassView *updateBadgeGlass;
@property NSImageView *updateBadgeArrow;
@property NSButton *speechClickButton;
@property NSTask *updateTask;
@property NSTimer *usageTimer;
// 上一次全量聚合的时刻：面板由悬停触发，短时间内反复进出热区不必每次重算。
@property NSTimeInterval lastUsageRefreshAt;
@property NSTimer *quotaClockTimer;
@property NSTimer *systemMetricsTimer;
@property CCPetsSystemMonitor *systemMonitor;
// 菜单栏图标。显示位置为「仅桌宠」时为 nil。
@property CCPetsStatusItemController *statusItemController;
@end
