#import <Foundation/Foundation.h>

// The UI sends configuration operations over private pipes. Replies contain
// only field errors or a save result, never either stored token.
@interface CCPetsRemoteService : NSObject
+ (NSDictionary *)requestForProvider:(NSString *)provider payload:(NSDictionary *)request confirmSave:(BOOL (^)(void))confirmSave;
+ (NSTask *)adapterTaskForProvider:(NSString *)provider arguments:(NSArray<NSString *> *)arguments;
@end
