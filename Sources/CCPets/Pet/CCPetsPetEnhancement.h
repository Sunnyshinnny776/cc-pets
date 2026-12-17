#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface CCPetsClip : NSObject
// A zero target preserves the native resolution for looping clips.
- (NSArray *)decodeFrames;
- (NSArray *)decodeFramesForSize:(CGSize)pixels;
@property(nonatomic, readonly) NSArray<NSNumber *> *keyTimes;
@property(nonatomic, readonly) NSTimeInterval duration;
@property(nonatomic, readonly) NSUInteger weight;
@property(nonatomic, readonly) NSTimeInterval cooldown;
@end

// Each sheet gets a fresh playback state. A missing or stale sidecar returns nil.
@interface CCPetsPetEnhancement : NSObject
@property(nonatomic, readonly) BOOL smooth;
@property(nonatomic, readonly) BOOL byteMochiActions;
@property(nonatomic, readonly) BOOL workActions;
@property(nonatomic, readonly) BOOL darkFurEdges;
@property(nonatomic, readonly) NSArray *idleLayers;
@property(nonatomic, readonly) NSArray<NSDictionary *> *parts;
@property(nonatomic, readonly) NSString *motion;
@property(nonatomic, readonly) NSDictionary *breathing;
@property(nonatomic, readonly) NSNumber *fixedIdleFrame;
@property(nonatomic, readonly) BOOL disableScan;
@property(nonatomic, readonly) BOOL disableTracking;
@property(nonatomic, readonly) BOOL disableEmotes;
@property(nonatomic, readonly) BOOL rigid;
@property(nonatomic, readonly) NSDictionary<NSString *, CCPetsClip *> *clips;
@property(nonatomic, readonly) NSArray<NSString *> *idleActions;
@property(nonatomic, readonly) double intervalScale;
+ (instancetype)loadForSprite:(NSString *)path rowCount:(NSInteger)rows;
// Advance once per idle frame, never on repaint or resize.
- (NSInteger)nextIdleFrame:(NSInteger)frame;
// Returns a CGImage owned by ARC for the frame cache.
- (id)displayFrame:(id)frame;
@end
