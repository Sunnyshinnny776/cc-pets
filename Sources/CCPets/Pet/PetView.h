#import <Cocoa/Cocoa.h>

// 连击互动配置的 defaults 键（PetInteraction*Key）定义在 CCPetsPreferences，菜单、设置页和
// 点击处理共用同一组。
#import "CCPetsPreferences.h"

@interface PetView : NSView <NSMenuDelegate>
@property(nonatomic) NSImage *sheet;
@property(nonatomic) NSInteger spriteRowCount;
@property(nonatomic) NSInteger lookDirection;
@property(nonatomic) NSInteger frameIndex;
@property(nonatomic) NSInteger rowIndex;
@property NSArray<NSNumber *> *frames;
// 与 frames 等长，每项是该帧要停留几个动画节拍。全 1 就是原来的匀速播放。
@property NSArray<NSNumber *> *frameHolds;
// 与 frames 等长的行号。为 nil 时整段都用 rowIndex；转头要横跨 row 9/10 两行，
// 只有逐帧带行号才播得出来。
@property NSArray<NSNumber *> *frameRows;
@property NSUInteger sequenceIndex;
@property BOOL oneShot;
@property BOOL draggingPet;
@property(nonatomic) BOOL agentActive;
@property NSPoint dragStartMouse;
@property NSString *currentPetID;
@property id globalMouseMonitor;
@property id localMouseMonitor;
@property(copy) void (^pocketHoverChanged)(BOOL hovering);
@property(copy) void (^dragStateChanged)(BOOL dragging);
@property(copy) void (^interactionPhraseRequested)(NSString *tag);
@property(copy) NSArray<NSDictionary *> *(^petOptionsRequested)(void);
// 有可安装的新版本时返回版本号，否则 nil。右键菜单据此决定要不要在顶层放「更新到 x.y.z…」。
@property(copy) NSString *(^pendingUpdateVersionRequested)(void);
@property(copy) void (^switchPetRequested)(NSString *petID);
@property(copy) BOOL (^deletePetRequested)(NSString *petID);
@property NSCache<NSString *, NSImage *> *petMenuPreviewCache;
@property NSPanel *petMenuPreviewPanel;
@property NSImageView *petMenuPreviewImageView;
@property NSTimer *frameTimer;
@property(nonatomic) BOOL animationSuspended;
@property BOOL lowPowerMode;
@property BOOL reduceMotion;
- (instancetype)initWithFrame:(NSRect)frame sheet:(NSImage *)sheet rowCount:(NSInteger)rowCount
                   spritePath:(NSString *)path;
- (void)applySheet:(NSImage *)sheet petID:(NSString *)petID rowCount:(NSInteger)rowCount
        spritePath:(NSString *)path;
- (void)handleAgentEvent:(NSString *)event tool:(NSString *)tool failed:(BOOL)failed;
- (void)resetAgentToIdle;
- (void)playRow:(NSInteger)row throughFrame:(NSInteger)last oneShot:(BOOL)oneShot;
@end

@class CCPetsPetEnhancement;
// 把图集里的一格画成指定大小的 CGImage，桌宠和小信使共用。不依赖视图，可以在后台线程调用。
id RenderPetCell(NSImage *sheet, NSInteger rows, CCPetsPetEnhancement *enhancement, NSInteger row, NSInteger frame,
    NSSize pointSize, CGFloat scale);

// 右键菜单（现建）与菜单收起后的收尾，实现在 PetView+Menu.m。桌宠右键和菜单栏图标右键共用。
@interface PetView (Menu)
- (NSMenu *)buildContextMenu;
- (void)finishContextMenu;
@end
