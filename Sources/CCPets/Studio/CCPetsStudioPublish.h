#import <Foundation/Foundation.h>
#include <errno.h>
#include <stdio.h>

// Never replace a destination created by a competing installer. Keep the original
// intact in the workspace if its name has been reclaimed before rollback.
static inline BOOL CCPetsStudioPublish(NSString *stage, NSString *target, NSString *backup, NSError **error) {
    if (backup && renamex_np(target.fileSystemRepresentation, backup.fileSystemRepresentation, RENAME_EXCL)) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }
    if (!renamex_np(stage.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_EXCL)) return YES;
    int failure = errno;
    if (backup) renamex_np(backup.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_EXCL);
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:failure userInfo:nil];
    return NO;
}
