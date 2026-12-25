#import <Cocoa/Cocoa.h>

@class PetView;

// 跨会话消息的小信使：带着信跑到桌宠身前，把信抛出去，再从另一侧跑走。
// 点击穿透的子窗口只在这一趟里存在，动画全部交给 Core Animation，没有定时器。
// 返回信的落点（屏幕坐标），nil 表示交到桌宠怀里。出发和抬手时各问一次。
typedef NSValue *(^CCPetsCourierTarget)(void);

@interface CCPetsCourier : NSObject
- (instancetype)initWithPetView:(PetView *)petView;
// 抬手抛信前又来的信交给同一只，抬手后来的另派一只。每只按数量连抛，最多二十封。
// 桌宠不可见或减弱动态效果时返回 NO。
- (BOOL)deliverLetters:(NSUInteger)count target:(CCPetsCourierTarget)target;
// 桌宠隐藏、屏幕睡眠或关掉开关时全部收掉，并释放缓存的帧。
- (void)cancel;
// 按出发先后，每只在场的信使一项。
@property(readonly) NSArray<NSPanel *> *panels;
@property(readonly) NSArray<NSNumber *> *letterCounts;
// 最后一趟结束后帧还保留多久，默认 10 分钟。
@property NSTimeInterval frameLifetime;
@property(readonly) NSArray *cachedFrames;
@end
