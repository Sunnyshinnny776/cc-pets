#import <QuartzCore/QuartzCore.h>

// 同坐标系的透明图层，随父图层暂停，不单独注册时钟。
@interface CCPetsIdleLayers : NSObject
@property(nonatomic, readonly) CALayer *root;
@property(nonatomic, readonly) BOOL needsGazeDirection;
@property(nonatomic, readonly) NSInteger ticksUntilMotion;
- (void)skipQuietTicks:(NSInteger)ticks;
- (instancetype)initWithFrames:(NSArray *)frames parts:(NSArray<NSDictionary *> *)parts;
- (void)configureBreathing:(NSDictionary *)spec;
- (void)applyBreath:(CAKeyframeAnimation *)curve;
- (void)stopBreathing;
- (void)resize:(CGSize)size;
- (void)setVisible:(BOOL)visible reduceMotion:(BOOL)reduce lowPower:(BOOL)lowPower;
- (void)tickLookingToward:(CGPoint)direction;
@end
