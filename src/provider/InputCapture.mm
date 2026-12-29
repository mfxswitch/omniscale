// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include <atomic>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <sys/stat.h>
#include <unistd.h>

namespace {
constexpr uint64_t maxBytes = 2000000000, maxFrames = 150;
constexpr uint64_t maxPending = 512ull << 20;
// Shared with InputCapture.swift. Only the manager writes stop.
struct Header {
    char magic[8] = {'O','M','N','I','C','A','P','1'};
    uint32_t status = 0, count = 0;
    uint64_t bytes = 32, stop = 0;
};
static_assert(sizeof(Header) == 32);
enum Status : uint32_t { Recording, Finished, Unsupported, Failed, Backpressure };

struct Job {
    int fd;
    Header header; // writer queue only
    std::atomic<uint64_t> pending{0};
    std::atomic<bool> failed{false};
    __weak id scaler = nil;
    uint64_t reserved = sizeof(Header), count = 0;
    uint64_t last = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    explicit Job(int file) : fd(file) {}
    ~Job() { close(fd); }
};

// Never destroyed. Queued work can still run while the process exits.
auto &gate = *new std::mutex;
auto &current = *new std::shared_ptr<Job>;
std::atomic<bool> armed{false};
dispatch_queue_t writer;
dispatch_source_t watcher;

bool store(int fd, const void *src, size_t size, off_t offset) {
    while (size) {
        ssize_t n = pwrite(fd, src, size, offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        offset += n;
        size -= n;
        src = static_cast<const char *>(src) + n;
    }
    return true;
}

// Called under gate. Finish behind all previously scheduled frames.
void finish(Status status) {
    auto job = std::move(current);
    armed.store(false);
    dispatch_async(writer, ^{
        job->header.status = job->failed ? Failed : status;
        store(job->fd, &job->header, offsetof(Header, stop), 0);
    });
}

void checkStop(std::weak_ptr<Job> expected) {
    std::lock_guard lock(gate);
    if (!current || expected.lock() != current) return;
    uint64_t stop = 0;
    if (current->failed || pread(current->fd, &stop, sizeof(stop), offsetof(Header, stop)) != sizeof(stop)
        || stop || clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - current->last > 3000000000ull) {
        finish(Finished);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100*NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ checkStop(expected); });
}

void begin(NSString *path) {
    std::unique_lock lock(gate);
    if (current) return;
    int fd = open(path.fileSystemRepresentation, O_RDWR|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
    if (fd < 0) return;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_uid != getuid()
        || st.st_size || unlink(path.fileSystemRepresentation)) {
        close(fd);
        return;
    }
    // Both sides hold this anonymous file. Even a crash leaves no large cache file.
    auto job = std::make_shared<Job>(fd);
    if (!store(fd, &job->header, sizeof(Header), 0)) return;
    current = job;
    armed.store(true);
    lock.unlock();
    checkStop(job);
}

unsigned pixelBytes(MTLPixelFormat format) {
    switch (format) {
        case MTLPixelFormatR8Unorm: case MTLPixelFormatR8Snorm: case MTLPixelFormatR8Uint: return 1;
        case MTLPixelFormatRG8Unorm: case MTLPixelFormatRG8Snorm:
        case MTLPixelFormatR16Unorm: case MTLPixelFormatR16Float: case MTLPixelFormatDepth16Unorm: return 2;
        case MTLPixelFormatDepth32Float: case MTLPixelFormatDepth32Float_Stencil8:
        case MTLPixelFormatR32Float: case MTLPixelFormatRG16Float: case MTLPixelFormatRG16Snorm:
        case MTLPixelFormatRG16Unorm: case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatRGBA8Unorm_sRGB:
        case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: case MTLPixelFormatRGB10A2Unorm:
        case MTLPixelFormatBGR10A2Unorm: case MTLPixelFormatRG11B10Float: case MTLPixelFormatRGB9E5Float: return 4;
        case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA16Float: case MTLPixelFormatRGBA16Unorm: return 8;
        case MTLPixelFormatRGBA32Float: return 16;
        default: return 0;
    }
}

// Preserve descriptor and per-frame values independently, including dynamic
// resolution and optional properties on newer MetalFX implementations.
NSDictionary *values(id object, NSString *keys) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in [keys componentsSeparatedByString:@" "]) {
        if ([object respondsToSelector:NSSelectorFromString(key)])
            result[key] = [object valueForKey:key];
        else if ([key isEqualToString:@"isDepthReversed"] && [object respondsToSelector:@selector(depthReversed)])
            result[key] = [object valueForKey:@"depthReversed"];
    }
    return result;
}

struct Surface {
    NSString *name;
    id<MTLTexture> texture;
    NSUInteger offset = 0, row = 0;
};

void record(const MFXSwitchTemporalFrame *frame) {
    auto job = current;
    if (!job || job->failed) return;
    id<MTLFXTemporalScaler> s = (__bridge id)frame->scaler;
    if (job->count && job->scaler != s) return;
    if (frame->metal4) return finish(Unsupported);
    job->scaler = s;
    job->last = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    id<MTLCommandBuffer> cb = (__bridge id)frame->commandBuffer;
    id descriptor = (__bridge id)frame->descriptor;
    if (!s.colorTexture || !s.depthTexture || !s.motionTexture) return finish(Unsupported);
    Surface surfaces[] = {{@"color",s.colorTexture}, {@"depth",s.depthTexture}, {@"motion",s.motionTexture},
                          {@"exposure",s.exposureTexture}, {@"reactiveMask",s.reactiveMaskTexture}};
    NSMutableDictionary *textures = [NSMutableDictionary dictionary];
    uint64_t size = 0;
    for (auto &plane : surfaces) {
        auto t = plane.texture;
        if (!t) continue;
        unsigned bpp = pixelBytes(t.pixelFormat);
        if (!bpp || t.textureType != MTLTextureType2D || t.framebufferOnly ||
            t.storageMode == MTLStorageModeMemoryless || t.device != cb.device) return finish(Unsupported);
        plane.offset = size;
        plane.row = t.width * bpp;
        textures[plane.name] = @{@"width":@(t.width), @"height":@(t.height), @"pixelFormat":@(t.pixelFormat),
            @"offset":@(size), @"bytesPerRow":@(plane.row), @"swizzle":@[@(t.swizzle.red),@(t.swizzle.green),
            @(t.swizzle.blue),@(t.swizzle.alpha)]};
        size = (size + plane.row * t.height + 255) & ~255ull;
    }
    NSData *json;
    @try {
        NSDictionary *metadata = @{
            @"timeNs":@(job->last), @"reset":@(frame->reset), @"textures":textures, @"payloadBytes":@(size),
            @"outputWidth":@(s.outputTexture.width), @"outputHeight":@(s.outputTexture.height),
            @"descriptor":values(descriptor, @"inputWidth inputHeight outputWidth outputHeight colorTextureFormat depthTextureFormat motionTextureFormat outputTextureFormat isAutoExposureEnabled isInputContentPropertiesEnabled inputContentMinScale inputContentMaxScale isOutputResolutionMotionVectorsEnabled isJitteredMotionVectorsEnabled isReactiveMaskTextureEnabled reactiveMaskTextureFormat requiresSynchronousInitialization"),
            @"scaler":values(s, @"inputContentWidth inputContentHeight preExposure jitterOffsetX jitterOffsetY motionVectorScaleX motionVectorScaleY reset isDepthReversed colorContentOffsetX colorContentOffsetY depthContentOffsetX depthContentOffsetY motionContentOffsetX motionContentOffsetY reactiveMaskContentOffsetX reactiveMaskContentOffsetY outputOffsetX outputOffsetY")
        };
        json = [NSJSONSerialization dataWithJSONObject:metadata options:0 error:nil];
    } @catch (NSException *error) {
        return finish(Unsupported);
    }
    if (!json) return finish(Failed);
    uint64_t total = sizeof(uint32_t) + json.length + size;
    if (total > maxBytes - job->reserved) return finish(Finished);
    if (job->pending.load() + size > maxPending) return finish(Backpressure);
    id<MTLBuffer> buffer = [cb.device newBufferWithLength:size options:MTLResourceStorageModeShared];
    if (!buffer) return finish(Failed);
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (!blit) return finish(Failed);
    id<MTLFence> fence = [s respondsToSelector:@selector(fence)] ? s.fence : nil;
    if (fence) [blit waitForFence:fence];
    for (auto &plane : surfaces) {
        auto t = plane.texture;
        if (!t) continue;
        MTLBlitOption options = t.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 ?
            MTLBlitOptionDepthFromDepthStencil : MTLBlitOptionNone;
        [blit copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                   sourceSize:MTLSizeMake(t.width,t.height,1) toBuffer:buffer destinationOffset:plane.offset
        destinationBytesPerRow:plane.row destinationBytesPerImage:0 options:options];
    }
    if (fence) [blit updateFence:fence];
    [blit endEncoding];
    job->reserved += total;
    ++job->count;
    job->pending += size;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    __block bool ok = false;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> command) {
        (void)buffer; // retain even with commandBufferWithUnretainedReferences
        ok = command.status == MTLCommandBufferStatusCompleted;
        dispatch_semaphore_signal(ready);
    }];
    // Only the file writer waits. Preserve encode order even across queues.
    dispatch_async(writer, ^{
        auto &h = job->header;
        uint32_t length = (uint32_t)json.length;
        if (job->failed || dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 10*NSEC_PER_SEC))
            || !ok || !store(job->fd, &length, 4, h.bytes)
            || !store(job->fd, json.bytes, length, h.bytes + 4)
            || !store(job->fd, buffer.contents, size, h.bytes + 4 + length)) {
            job->failed = true;
        } else {
            ++h.count;
            h.bytes += total;
            if (!store(job->fd, &h, offsetof(Header, stop), 0)) job->failed = true;
        }
        job->pending -= size;
    });
    if (job->count == maxFrames || job->reserved == maxBytes) finish(Finished);
}
}

extern "C" void omni_capture_start(const char *activityPath) {
    NSString *path = [@(activityPath) stringByAppendingString:@".capture"];
    int fd = open(path.stringByDeletingLastPathComponent.fileSystemRepresentation, O_EVTONLY|O_CLOEXEC);
    if (fd < 0) return;
    writer = dispatch_queue_create("io.github.mfxswitch.omniscale.capture", DISPATCH_QUEUE_SERIAL);
    watcher = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, DISPATCH_VNODE_WRITE,
                                     dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    if (!watcher) { close(fd); return; }
    dispatch_source_set_event_handler(watcher, ^{ @autoreleasepool { begin(path); } });
    dispatch_source_set_cancel_handler(watcher, ^{ close(fd); });
    dispatch_resume(watcher);
    begin(path);
}

extern "C" void omni_capture_frame(const MFXSwitchTemporalFrame *frame) {
    if (!armed.load(std::memory_order_relaxed)) return;
    std::lock_guard lock(gate);
    @autoreleasepool { record(frame); }
}
