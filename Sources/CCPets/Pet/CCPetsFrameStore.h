#import <Cocoa/Cocoa.h>

// Playback keeps the original sheet as a fallback for malformed or unavailable caches.
NSImage *LoadPetPlaybackImage(NSString *path, NSSize cellSize, NSInteger rows);
BOOL PreparePetFrames(NSString *path, NSInteger rows);
BOOL PetHasFrameStore(NSImage *sheet);
CGImageRef CopyPetFrame(NSImage *sheet, NSInteger rows, NSInteger row, NSInteger frame) CF_RETURNS_RETAINED;
