#import <Cocoa/Cocoa.h>
@class CCPetsFormBuilder;

@interface CCPetsPetStudio : NSObject
@property(nonatomic, readonly) CCPetsFormBuilder *form;
- (void)refresh;
@end
