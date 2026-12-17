#import <Cocoa/Cocoa.h>

// Playback keeps the original sheet as a fallback for malformed or unavailable caches.
NSImage *LoadPetPlaybackImage(NSString *path, NSSize cellSize, NSInteger rows);
BOOL PreparePetFrames(NSString *path, NSInteger rows);
// Read-only picker access. Never replace the current pet's store for another preview.
CGImageRef CopyCachedIdleStrip(NSString *path, NSData *source, NSInteger rows, size_t height) CF_RETURNS_RETAINED;
BOOL PetHasFrameStore(NSImage *sheet);
// A menu needs just the first pose. Use either a playback image or the verified disk cache.
NSImage *CachedPetFirstFrame(NSImage *sheet, NSString *path, NSInteger rows);
CGImageRef CopyPetFrame(NSImage *sheet, NSInteger rows, NSInteger row, NSInteger frame) CF_RETURNS_RETAINED;
