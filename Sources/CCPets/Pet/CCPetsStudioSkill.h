#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, CCPetsStudioState) {
    CCPetsStudioAbsent,
    CCPetsStudioCurrent,
    CCPetsStudioOutdated,
    CCPetsStudioNewer,
    CCPetsStudioModified,
    CCPetsStudioUnmanaged,
};

// The UI constructs one instance for each supported client. Inspection never writes.
@interface CCPetsStudioSkill : NSObject
@property(nonatomic, readonly) NSString *client;
@property(nonatomic, readonly) NSString *directory;
@property(nonatomic, readonly) NSString *bundledVersion;
@property(nonatomic, readonly) NSString *installedVersion;
@property(nonatomic, readonly) NSString *backupPath;
@property(nonatomic, readonly) CCPetsStudioState state;
- (instancetype)initWithSource:(NSString *)source home:(NSString *)home client:(NSString *)client;
- (void)refresh;
- (BOOL)installBackingUpChanges:(BOOL)approved error:(NSError **)error;
- (BOOL)uninstallBackingUpChanges:(BOOL)approved error:(NSError **)error;
@end
