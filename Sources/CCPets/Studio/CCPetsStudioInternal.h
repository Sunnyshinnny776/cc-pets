#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "CCPetsPetValidation.h"

// Private to the short-lived Studio CLI. All validation failures unwind to its entry point.
void STFail(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2) __attribute__((noreturn));
void STRequire(BOOL condition, NSString *message);
NSString *STPath(NSString *directory, NSString *name);
NSString *STAbsolute(NSString *path);
NSString *STName(NSString *name);
NSString *STHash(NSData *data);
NSData *STRead(NSString *path, NSUInteger limit);
NSData *STJSON(id object);
id STReadJSON(NSString *path, Class type);
void STWrite(NSData *data, NSString *path);
void STDirectory(NSString *path);
BOOL STExists(NSString *path);
BOOL STDirectoryExists(NSString *path);
NSString *STWorkspace(NSString *name);
NSString *STRun(NSString *output);
NSDictionary *STInstall(NSString *source, NSString *name, NSString *mode);
NSDictionary *STRuntimeFiles(NSString *source, NSUInteger *remaining);
NSDictionary *STBudgetReport(NSUInteger remaining);
NSUInteger STExportLayers(NSString *source, NSString *output);
NSString *STSourceName(NSString *source);
NSString *STSourcePath(NSString *source);
extern const NSUInteger STSheetLimit, STAssetLimit;

@interface STImage : NSObject
@property(nonatomic, readonly) CGImageRef cg;
@property(nonatomic, readonly) NSUInteger width, height;
+ (instancetype)decode:(NSData *)data pngOnly:(BOOL)png pixelLimit:(NSUInteger)limit;
- (STImage *)cropX:(NSUInteger)x y:(NSUInteger)y width:(NSUInteger)w height:(NSUInteger)h;
- (NSData *)png;
- (BOOL)hasVisibleAlpha;
- (NSData *)pixels;
@end

@interface STSheet : NSObject
@property(nonatomic, readonly) NSData *data;
@property(nonatomic, readonly) NSString *ext;
@property(nonatomic, readonly) STImage *image;
@property(nonatomic, readonly) NSUInteger rows, width, height;
@property(nonatomic, readonly) NSArray<STImage *> *idle;
+ (instancetype)read:(NSString *)path;
+ (instancetype)assemble:(NSString *)directory rows:(NSUInteger)rows;
- (NSArray<STImage *> *)framesForRow:(NSUInteger)row;
@end

STImage *STDecodeExtension(NSData *data, NSUInteger *remaining);
STImage *STCanvas(NSUInteger width, NSUInteger height, void (^draw)(CGContextRef));
NSUInteger STRowLength(NSUInteger row);
NSString *STRole(NSUInteger row);
NSArray<STImage *> *STSplitStrip(STImage *strip, NSUInteger count, NSString *name);
STImage *STPackLayers(NSArray<STImage *> *images);
NSArray<STImage *> *STLayerPreview(NSArray<STImage *> *images, NSArray *parts, BOOL smooth);
NSArray *STWarnings(NSArray<STImage *> *frames);
STImage *STContact(STSheet *sheet, BOOL references);
void STPreview(NSString *out, STSheet *original, STSheet *sheet, NSDictionary *config, NSArray<STImage *> *poses,
               NSArray *times, BOOL newPet, BOOL showRows, NSDictionary *budget);
void STClipGIF(NSString *out, NSString *name, NSArray<STImage *> *frames, NSArray *durations, BOOL smooth);
NSDictionary *STPlan(NSString *out, NSString *name, STSheet *sheet, NSUInteger rows, NSDictionary *opts);
void STCheckPlan(NSDictionary *opts, NSDictionary *origin, NSDictionary *config);
NSDictionary *STPackage(NSString *out, NSString *input, NSString *command, NSDictionary *opts);
BOOL STOrganic(NSString *kind);
BOOL STIsState(NSString *name);
NSNumber *STInterval(NSString *personality);
NSDictionary *STActionSettings(NSString *name, NSDictionary *spec, NSString *personality);
