// SPDX-License-Identifier: MIT
// Shared MetalFX input conversion, activity reporting and manager settings.
// Included once per dylib. This code never installs a hook.
#pragma once
#import <MetalFX/MetalFX.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "fsr4_activity.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdio.h>
#import <stdarg.h>
#import <string.h>
#import <unistd.h>
#import <fcntl.h>
#import <notify.h>
#import <sys/mman.h>
#import <dispatch/dispatch.h>
#import <stdatomic.h>
#import <time.h>
#ifndef FSR4_PROVIDER_PLUGINS
#import "../src/live/fsr4_live.h"

// A newer hook may be loaded beside an older encoder. Never read a V2-sized
// frame through the V1 entry point or silently discard an active subrect.
extern int fsr4_encode_live_frame_v2(const Fsr4LiveFrameV2 *) __attribute__((weak_import));
extern int fsr4_encode_live_frame_with_fence_v2(const Fsr4LiveFrameV2 *, void *) __attribute__((weak_import));
extern void fsr4_invalidate_live_owner(void *, void *) __attribute__((weak_import));
extern void fsr4_release_live_owner(void *, void *) __attribute__((weak_import));
#endif

#import "fsr4_temporal_input.h"

// Positive values match the live panel profiles. Negative values select MetalFX.
typedef NS_ENUM(int, UpscalerMode) {
    ModeSystem = -1, ModeV3 = -2, ModeV4 = -3, ModeBBR = -4,
    ModeUnmanaged = 0, ModeFull = 2, ModeFullRG = 4, ModeLite = 5, ModeLiteRG = 7
};
extern void fsr4_live_select_global_profile(int profile);

@interface Fsr4OwnerLifetime : NSObject {
@public Fsr4TemporalInput input; BOOL replaced; IMP original;
    UpscalerMode mode;
    BOOL fallback;
    FSR4Window window;
    FSR4Sampler *sampler;
}
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic, copy) MTLFXTemporalScalerDescriptor *descriptor;
@property(nonatomic, strong) id<MTLFXTemporalScaler> alternate;
@property(nonatomic, assign) void *owner;
@end

@implementation Fsr4OwnerLifetime
#ifndef FSR4_PROVIDER_PLUGINS
- (void)dealloc {
    if (_owner && fsr4_release_live_owner)
        fsr4_release_live_owner((__bridge void *)_device, _owner);
}
#endif

@end

static void hook_log(const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    fprintf(stderr, "[fsr4] %s\n", buf);
    const char *path = getenv("FSR4_HOOK_LOG");
    if (!path || !path[0]) return;
    FILE *f = fopen(path, "a");
    if (!f) return;
    fprintf(f, "[fsr4] %s\n", buf);
    fclose(f);
}

static Fsr4OwnerLifetime *make_lifetime(id scaler, id desc, id<MTLDevice> device) {
    Fsr4OwnerLifetime *lifetime = [Fsr4OwnerLifetime new];
    lifetime.device = device;
    lifetime.owner = (__bridge void *)scaler;
    fsr4_prepare_scaler(scaler, desc, &lifetime->input);
    const int *flags = lifetime->input.flags;
    MTLFXTemporalScalerDescriptor *d = desc;
    hook_log("scaler %p created: desc in %lux%lu out %lux%lu color %lu depth %lu motion %lu out %lu "
             "jitteredMV=%d outputResMV=%d autoExposure=%d inputContentProps=%d minScale %.3f maxScale %.3f",
             scaler, (unsigned long)d.inputWidth, (unsigned long)d.inputHeight,
             (unsigned long)d.outputWidth, (unsigned long)d.outputHeight,
             (unsigned long)d.colorTextureFormat, (unsigned long)d.depthTextureFormat,
             (unsigned long)d.motionTextureFormat, (unsigned long)d.outputTextureFormat,
             flags[0], flags[1], flags[2], flags[3], d.inputContentMinScale, d.inputContentMaxScale);
    return lifetime;
}

#ifndef FSR4_PROVIDER_PLUGINS
static int fsr4_replace_encode(id scaler, id command, Fsr4OwnerLifetime *owner, BOOL reset) {
    return owner && fsr4_encode_scaler(scaler, command, &owner->input, reset);
}
#endif

// Keep the original timestamp first for older launchers. The hook writes only
// aggregate values to mapped memory. The kernel releases the lock on exit.
static int activity_fd = -1;
typedef struct {
    uint64_t timestamp, dimensions, fps, fallback, gpuNs;
    uint32_t steamID, steamRoute; // Static metadata, populated once at load.
    uint64_t fgTimestamp, fgGpuNs, fgSource;
#ifdef FSR4_PLUGIN_ACTIVITY
    uint64_t encodedProfile;
#endif
} HookActivityRecord;

static void identify_steam_game(HookActivityRecord *record) {
    BOOL plugin = getenv("MFXSWITCH_NOTPROTON") || getenv("NOTPROTON_GAME_CWD");
    if (!plugin && !getenv("FSR4_STEAM_NATIVE")) return;
    record->steamRoute = plugin ? 2 : 1;
    const char *keys[] = {"STEAM_COMPAT_APP_ID", "SteamAppId", "SteamGameId"};
    for (unsigned i = plugin ? 0 : 1; i < 3; ++i) {
        const char *value = getenv(keys[i]);
        if (!value || !*value || strspn(value, "0123456789") != strlen(value)) continue;
        unsigned long long appID = strtoull(value, NULL, 10);
        if (!appID || appID > UINT32_MAX) continue;
        record->steamID = (uint32_t)appID;
        return;
    }
}
static HookActivityRecord *activity;

static FSR4TimedCommands *begin_sample(FSR4Sampler *sample, id<MTLCommandBuffer> command) {
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (!sample->samples || atomic_load(&sample->busy) || sample->cost || now - sample->time < 50000000) return nil;
    atomic_store(&sample->busy, true);
    sample->time = now;
    [command.device sampleTimestamps:&sample->cpuStart gpuTimestamp:&sample->gpuStart];
    FSR4TimedCommands *timed = [FSR4TimedCommands new];
    timed.target = command;
    timed.samples = sample->samples;
    return timed;
}

static uint64_t update_window(FSR4Window *window, FSR4Sampler *sampler) {
    uint64_t cost = 0, timestamp = 0;
    if (sampler && !atomic_load(&sampler->busy)) {
        cost = sampler->cost;
        timestamp = sampler->time;
        sampler->cost = 0;
    }
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    fsr4_window_add(window, now, timestamp, cost);
    // Sample every frame locally, publish at most 10 times per second per stream.
    if (now - window->published < 100000000) return 0;
    window->published = now;
    return now;
}

static void report_activity(Fsr4OwnerLifetime *owner) {
    uint64_t now = update_window(&owner->window, owner->sampler);
    if (!now) return;
    uint64_t frame = owner->window.frameNs;
    __atomic_store_n(&activity->gpuNs, owner->window.gpuNs, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->dimensions, owner->input.dimensions, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->fps, frame ? (1000000000ULL + frame/2) / frame : 0, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->fallback, owner->fallback, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->timestamp, now, __ATOMIC_RELEASE);
}

static char activity_path[PATH_MAX];
static NSString *sandboxModePath;
static int discoveryToken = NOTIFY_TOKEN_INVALID;

// The sandbox gives the game a bundle-specific Darwin cache. The manager can
// reach this directory without opening the game's private home container.
static NSString *sandbox_activity_directory(void) {
    char base[PATH_MAX];
    size_t n = confstr(_CS_DARWIN_USER_CACHE_DIR, base, sizeof(base));
    if (!n || n > sizeof(base)) return nil;
    NSString *cache = @(base);
    if (![cache.lastPathComponent isEqualToString:NSBundle.mainBundle.bundleIdentifier]) return nil;
    return [cache stringByAppendingPathComponent:@"fsr4-native-macos/activity-v1"];
}

static void announce_activity(void) {
    if (!sandboxModePath) return;
    NSString *session = @(activity_path).lastPathComponent;
    void (^announce)(void) = ^{
        @autoreleasepool {
            [NSDistributedNotificationCenter.defaultCenter
                postNotificationName:@"org.fsr4mac.sandbox.loaded.v1"
                object:session userInfo:nil deliverImmediately:YES];
        }
    };
    // Subscribe before posting. A manager launched later asks us to announce
    // again, even when the game isn't pumping the main run loop.
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    notify_register_dispatch("org.fsr4mac.sandbox.discover.v1", &discoveryToken, queue, ^(int token) {
        announce();
    });
    dispatch_async(queue, announce);
}

static void start_activity(void) {
    NSString *sandbox = sandbox_activity_directory();
    NSString *directory = sandbox ?: [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Caches/fsr4-native-macos/activity-v1"];
    if (![NSFileManager.defaultManager createDirectoryAtPath:directory
        withIntermediateDirectories:YES attributes:nil error:NULL]) return;
    NSString *file = [directory stringByAppendingFormat:@"/%d-%@.live", getpid(), NSUUID.UUID.UUIDString];
    if (![file getFileSystemRepresentation:activity_path maxLength:sizeof(activity_path)]) return;
    int fd = open(activity_path, O_RDWR|O_CREAT|O_EXCL|O_EXLOCK|O_NONBLOCK|O_CLOEXEC, 0600);
    if (fd < 0) return;
    if (ftruncate(fd, sizeof(HookActivityRecord)) == 0) {
        void *page = mmap(NULL, sizeof(HookActivityRecord), PROT_READ|PROT_WRITE, MAP_SHARED, fd, 0);
        if (page != MAP_FAILED) {
            identify_steam_game(page);
            activity = page;
            activity_fd = fd;
            if (sandbox) sandboxModePath = [file stringByAppendingString:@".mode"];
            return;
        }
    }
    unlink(activity_path);
    close(fd);
}

__attribute__((destructor)) static void stop_activity(void) {
    if (activity_fd < 0) return;
    if (discoveryToken != NOTIFY_TOKEN_INVALID) notify_cancel(discoveryToken);
    if (sandboxModePath) unlink(sandboxModePath.fileSystemRepresentation);
    unlink(activity_path);
    munmap(activity, sizeof(HookActivityRecord));
    close(activity_fd);
}

// Observe the parent directory because atomic saves replace the file inode.
// The render thread only consumes an in-memory selection at frame boundaries.
static dispatch_source_t modeWatcher;
static _Atomic(int) requestedMode;

static UpscalerMode parse_mode(NSString *name) {
#ifdef FSR4_PROVIDER_PLUGINS
    if ([name hasPrefix:@"plugin:"]) {
        extern int fsr4_plugin_mode(const char *);
        return (UpscalerMode)fsr4_plugin_mode([name substringFromIndex:7].UTF8String);
    }
#endif
    if ([name isEqualToString:@"system"]) return ModeSystem;
    if ([name isEqualToString:@"V3"]) return ModeV3;
    if ([name isEqualToString:@"V4"]) return ModeV4;
    if ([name isEqualToString:@"BBR"]) return ModeBBR;
    if ([name isEqualToString:@"full"]) return ModeFull;
    if ([name isEqualToString:@"liteRG"]) return ModeLiteRG;
    if ([name isEqualToString:@"fullRG"]) return ModeFullRG;
#ifdef FSR4_PROVIDER_PLUGINS
    if (![name isEqualToString:@"lite"]) return ModeUnmanaged;
#endif
    return ModeLite;
}

static UpscalerMode watch_global_mode(NSString *directory, NSString *initial) {
    if (sandboxModePath) directory = sandboxModePath.stringByDeletingLastPathComponent;
    NSString *path = sandboxModePath ?: [directory stringByAppendingPathComponent:@"override-mode"];
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES
                                            attributes:nil error:NULL];
    int fd = open(directory.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (fd >= 0) {
        modeWatcher = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
            DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
        if (modeWatcher) {
            dispatch_source_set_cancel_handler(modeWatcher, ^{ close(fd); });
            dispatch_source_set_event_handler(modeWatcher, ^{
                @autoreleasepool {
                    NSString *value = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
                    if (value.length) atomic_store(&requestedMode, parse_mode(value));
                }
            });
        } else close(fd);
    }
    NSString *name = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    UpscalerMode mode = parse_mode(name.length ? name : initial);
    atomic_store(&requestedMode, mode);
    if (modeWatcher) dispatch_resume(modeWatcher);
    else hook_log("Cannot watch the upscaler preference, using launch mode");
    return mode;
}

#ifdef FSR4_MFXSWITCH_PROVIDER
// Separate per-interpolator window. Never attribute a late completion to a new provider.
@interface FSR4FGMonitor : NSObject {
@public
    FSR4Window window;
    FSR4Sampler *sampler;
    unsigned source;
}
@end
@implementation FSR4FGMonitor
@end

id fsr4_fg_monitor(void) { return activity ? [FSR4FGMonitor new] : nil; }

id fsr4_fg_begin(FSR4FGMonitor *monitor, id command) {
    if (!monitor || ![command respondsToSelector:@selector(addCompletedHandler:)]) return command;
    if (!monitor->sampler) monitor->sampler = fsr4_sampler([command device]);
    return begin_sample(monitor->sampler, command) ?: command;
}

void fsr4_fg_end(FSR4FGMonitor *monitor, id command, id sampled, unsigned source) {
    if (!monitor || !activity) return;
    if (sampled != command) fsr4_finish_sample(monitor->sampler, sampled);
    if (monitor->source != source) {
        monitor->window = (FSR4Window){0};
        if (monitor->source) monitor->sampler = nil;
        monitor->source = source;
    }
    uint64_t now = update_window(&monitor->window, monitor->sampler);
    if (!now) return;
    __atomic_store_n(&activity->fgGpuNs, monitor->window.gpuNs, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->fgSource, source, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->fgTimestamp, now, __ATOMIC_RELEASE);
}
#endif
