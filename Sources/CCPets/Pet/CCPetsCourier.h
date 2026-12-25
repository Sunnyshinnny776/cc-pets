#import <Cocoa/Cocoa.h>

@class PetView;

// 跨会话消息的小信使：带着信跑到桌宠身前，把信抛出去，再从另一侧跑走。
// 形象固定用 spritePath 指向的内置宠物，不跟随当前宠物。帧在第一次送信时后台生成，之后一直留着。
// 点击穿透的子窗口只在这一趟里存在，动画全部交给 Core Animation，没有定时器。
// 返回信的落点（屏幕坐标），nil 表示交到桌宠怀里。出发和抬手时各问一次。
typedef NSValue *(^CCPetsCourierTarget)(void);

@interface CCPetsCourier : NSObject
- (instancetype)initWithPetView:(PetView *)petView spritePath:(NSString *)path;
// 抬手抛信前又来的信交给同一只，抬手后来的另派一只。每只按数量连抛，最多二十封。
// 桌宠不可见或减弱动态效果时返回 NO。
// landed 总会在主线程调用一次：第一封信到达落点时；没有信使可派或中途收掉时立即调用。
- (BOOL)deliverLetters:(NSUInteger)count target:(CCPetsCourierTarget)target landed:(dispatch_block_t)landed;
// 桌宠隐藏或屏幕睡眠时全部收掉，帧保留。
- (void)cancel;
// 关掉开关时释放帧。
- (void)releaseFrames;
// 按出发先后，每只在场的信使一项。
@property(readonly) NSArray<NSPanel *> *panels;
@property(readonly) NSArray<NSNumber *> *letterCounts;
@property(readonly) NSArray *cachedFrames;
@end
