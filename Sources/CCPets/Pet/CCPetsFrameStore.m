#import "CCPetsFrameStore.h"
#import "CCPetsImageLoader.h"
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <compression.h>
#import <objc/runtime.h>

// WebP decodes the entire sheet even when AppKit draws one cell. Keep independent
// lossless blocks in a disposable, memory-mapped file. One slot for the bundled
// pet and one for the last external pet, regardless of zoom or screen changes.
// Allow a 3x 8x9 sheet (4608 x 5616) within a 100 MiB RGBA raster budget.
static const NSUInteger MaxPixels = 25 * 1024 * 1024;
static const NSUInteger MaxBytes = 64 * 1024 * 1024;
static char StoreKey;
typedef struct {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    uint32_t version, rows, width, height;
    unsigned char source[CC_SHA256_DIGEST_LENGTH];
    uint32_t offsets[8 * 11 + 1];
} FrameHeader;

static NSString *StorePath(NSString *path) {
    NSString *home = NSProcessInfo.processInfo.environment[@"CC_PETS_HOME"];
    if (!home.length) home = [NSHomeDirectory() stringByAppendingPathComponent:@".cc-pets"];
    BOOL bundled = [path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.lastPathComponent
        isEqual:@"BundledPets"];
    return
        [home stringByAppendingPathComponent:bundled ? @"cache/frames/builtin.bin" : @"cache/frames/current.bin"];
}

static NSData *ReadBounded(NSString *path) {
    NSDictionary *info = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (![info.fileType isEqual:NSFileTypeRegular] || info.fileSize > MaxBytes) return nil;
    return [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
}

static NSData *OpenStore(NSString *file, NSData *source, NSInteger rows) {
    NSData *data = ReadBounded(file);
    if (data.length <= sizeof(FrameHeader) || data.length > MaxBytes) return nil;
    const FrameHeader *h = data.bytes;
    if (h->version != 1 || h->rows != rows || !h->width || !h->height ||
        h->width > MaxPixels / (8 * rows) / h->height)
        return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(source.bytes, (CC_LONG)source.length, hash);
    if (memcmp(hash, h->source, sizeof hash)) return nil;
    if (h->offsets[0] != sizeof(FrameHeader) || h->offsets[8 * rows] != data.length) return nil;
    for (NSInteger i = 0; i < 8 * rows; i++)
        if (h->offsets[i] >= h->offsets[i + 1]) return nil;
    // Cover dimensions and cell offsets as well as compressed bytes.
    CC_SHA256((const uint8_t *)data.bytes + sizeof hash, (CC_LONG)(data.length - sizeof hash), hash);
    return memcmp(hash, h->digest, sizeof hash) ? nil : data;
}

static NSData *BuildStore(NSString *file, NSData *source, NSInteger rows) {
    CGImageSourceRef reader = CGImageSourceCreateWithData((__bridge CFDataRef)source, NULL);
    if (!reader) return nil;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(reader, 0, NULL));
    NSUInteger w = [info[(id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger h = [info[(id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    // Never round fractional source cells, which would shift the sampling phase.
    if (!w || !h || w % 8 || h % rows || w > MaxPixels / h ||
        [info[(id)kCGImagePropertyOrientation] integerValue] > 1) {
        CFRelease(reader);
        return nil;
    }
    CGImageRef atlas = CGImageSourceCreateImageAtIndex(
        reader, 0,
        (__bridge CFDictionaryRef)
            @{(id)kCGImageSourceShouldCache : @NO});
    CFRelease(reader);
    if (!atlas) return nil;
    FrameHeader header = {
        .version = 1, .rows = (uint32_t)rows, .width = (uint32_t)(w / 8), .height = (uint32_t)(h / rows)};
    CC_SHA256(source.bytes, (CC_LONG)source.length, header.source);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    // Cropping the lazy WebP first can make ImageIO decode the whole sheet for every tile.
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) {
        CGImageRelease(atlas);
        return nil;
    }
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), atlas);
    CGImageRelease(atlas);
    const uint8_t *raster = CGBitmapContextGetData(ctx);
    NSMutableData *packed = [NSMutableData dataWithLength:sizeof header];
    size_t length = header.width * header.height * 4;
    NSMutableData *tile = [NSMutableData dataWithLength:length];
    NSMutableData *buffer = [NSMutableData dataWithLength:length + 4096];
    NSMutableData *scratch =
        [NSMutableData dataWithLength:compression_encode_scratch_buffer_size(COMPRESSION_LZFSE)];
    for (NSInteger i = 0; i < 8 * rows; i++) {
        header.offsets[i] = (uint32_t)packed.length;
        uint8_t *pixels = tile.mutableBytes;
        size_t origin = (i / 8) * header.height * w + (i % 8) * header.width;
        for (size_t y = 0; y < header.height; y++)
            memcpy(pixels + y * header.width * 4, raster + (origin + y * w) * 4, header.width * 4);
        size_t n = compression_encode_buffer(buffer.mutableBytes, buffer.length, pixels, length,
                                             scratch.mutableBytes, COMPRESSION_LZFSE);
        if (!n || packed.length + n > MaxBytes) break;
        [packed appendBytes:buffer.bytes length:n];
        header.offsets[i + 1] = (uint32_t)packed.length;
    }
    CGContextRelease(ctx);
    if (!header.offsets[8 * rows]) return nil;
    memcpy(packed.mutableBytes, &header, sizeof header);
    CC_SHA256((const uint8_t *)packed.bytes + sizeof header.digest, (CC_LONG)(packed.length - sizeof header.digest),
              header.digest);
    memcpy(packed.mutableBytes, header.digest, sizeof header.digest);
    [NSFileManager.defaultManager createDirectoryAtPath:file.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES
                                             attributes:@{
                                                 NSFilePosixPermissions : @0700
                                             }
                                                  error:nil];
    if (![packed writeToFile:file options:NSDataWritingAtomic error:nil]) return nil;
    return OpenStore(file, source, rows);
}

BOOL PreparePetFrames(NSString *path, NSInteger rows) {
    if (rows != 9 && rows != 11) return NO;
    NSData *source = ReadBounded(path);
    if (!source.length) return NO;
    NSString *file = StorePath(path);
    return OpenStore(file, source, rows) || BuildStore(file, source, rows);
}

NSImage *LoadPetPlaybackImage(NSString *path, NSSize cellSize, NSInteger rows) {
    if (rows != 9 && rows != 11) return nil;
    NSData *source = ReadBounded(path);
    NSImage *image = source.length ? [[NSImage alloc] initWithData:source] : nil;
    // NSImage.size is in points and can vary with PNG resolution metadata.
    NSImageRep *rep = image.representations.firstObject;
    NSInteger w = rep.pixelsWide, h = rep.pixelsHigh;
    if (w <= 0 || h <= 0 || (NSUInteger)w > MaxPixels / h || w * h < 4 * 1024 * 1024)
        return LoadPetSpriteImage(path, cellSize, rows);
    NSString *file = StorePath(path);
    NSData *store = OpenStore(file, source, rows);
    if (store) {
        objc_setAssociatedObject(image, &StoreKey, store, OBJC_ASSOCIATION_RETAIN);
    } else {
        // Cache misses (e.g. a freshly imported pet) must not block a pet switch.
        static dispatch_queue_t queue;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            queue = dispatch_queue_create(
                "com.universewang.cc-pets.frames",
                dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        });
        __weak NSImage *weakImage = image;
        dispatch_async(queue, ^{
            @autoreleasepool {
                if (!weakImage) return;
                NSData *ready = OpenStore(file, source, rows) ?: BuildStore(file, source, rows);
                NSImage *target = weakImage;
                if (ready && target) objc_setAssociatedObject(target, &StoreKey, ready, OBJC_ASSOCIATION_RETAIN);
            }
        });
    }
    return image;
}

BOOL PetHasFrameStore(NSImage *sheet) { return objc_getAssociatedObject(sheet, &StoreKey) != nil; }

static CGImageRef CopyStoredFrame(NSData *data, NSInteger rows, NSInteger row, NSInteger frame) {
    if (!data || row < 0 || row >= rows || frame < 0 || frame >= 8) return NULL;
    const FrameHeader *h = data.bytes;
    if (rows != h->rows) return NULL;
    NSInteger i = row * 8 + frame;
    size_t bytes = h->width * h->height * 4;
    NSMutableData *pixels = [NSMutableData dataWithLength:bytes];
    size_t n = compression_decode_buffer(pixels.mutableBytes, bytes, (const uint8_t *)data.bytes + h->offsets[i],
                                         h->offsets[i + 1] - h->offsets[i], NULL, COMPRESSION_LZFSE);
    if (n != bytes) return NULL;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef tile = CGImageCreate(h->width, h->height, 8, 32, h->width * 4, space,
                                    kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big, provider, NULL, NO,
                                    kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return tile;
}

CGImageRef CopyPetFrame(NSImage *sheet, NSInteger rows, NSInteger row, NSInteger frame) {
    return CopyStoredFrame(objc_getAssociatedObject(sheet, &StoreKey), rows, row, frame);
}

NSImage *CachedPetFirstFrame(NSImage *sheet, NSString *path, NSInteger rows) {
    if (rows != 9 && rows != 11) return nil;
    CGImageRef tile = sheet ? CopyPetFrame(sheet, rows, 0, 0) : NULL;
    if (!tile && path.length) {
        NSData *source = ReadBounded(path);
        if (source.length) tile = CopyStoredFrame(OpenStore(StorePath(path), source, rows), rows, 0, 0);
    }
    if (!tile) return nil;
    NSImage *image = [[NSImage alloc] initWithCGImage:tile size:NSZeroSize];
    CGImageRelease(tile);
    return image;
}

CGImageRef CopyCachedIdleStrip(NSString *path, NSData *source, NSInteger rows, size_t height) {
    if ((rows != 9 && rows != 11) || !source.length || source.length > MaxBytes || !height || height > 512)
        return NULL;
    NSData *data = OpenStore(StorePath(path), source, rows);
    if (!data) return NULL;
    size_t cell = (size_t)llround(height * 192.0 / 208.0);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, cell * 8, height, 8, 0, space,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) return NULL;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    for (NSInteger i = 0; i < 8; i++) {
        @autoreleasepool {
            CGImageRef tile = CopyStoredFrame(data, rows, 0, i);
            if (!tile) { CGContextRelease(ctx); return NULL; }
            CGContextDrawImage(ctx, CGRectMake(cell * i, 0, cell, height), tile);
            CGImageRelease(tile);
        }
    }
    CGImageRef result = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return result;
}
