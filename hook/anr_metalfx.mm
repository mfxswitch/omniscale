// SPDX-License-Identifier: MIT
// The launcher observes native FG as well as ANR. Standalone builds restore
// the original MetalFX IMP when ANR is off.
// When ANR 3x is selected, a lightweight presentation hook inserts the t=2/3 interpolated
// frame immediately after OutputInterpolated (t=1/3) on the caller's exact Metal 3 or Metal 4 queue.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#include "../src/anr/anr_live.h"
#include "../src/common/fsr4_fg_settings.h"
#include <array>
#include <atomic>
#include <chrono>
#include <map>
#include <mutex>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern id<MTLLibrary> fsr4_anr_helpers(id<MTLDevice>, NSString *, NSError **);

static IMP originalNew = NULL, originalNew4 = NULL;
static const void *lifetimeKey = &lifetimeKey;
static const void *distortionKey = &distortionKey;
static std::atomic<int> selectedMode{0}; // 0=MetalFX, 1=ANR 2x, 2=ANR 3x
static std::mutex methodMutex, settingsMutex;
static NSHashTable *owners = nil;
static dispatch_source_t settingsTimer;
static void encode(id, SEL, id);
static void resetNativeOnce(id, SEL, id);
struct AtomicClass {
    std::atomic<void *> value{nullptr};
    Class load(std::memory_order order = std::memory_order_seq_cst) const { return (__bridge Class)value.load(order); }
    void store(Class cls, std::memory_order order = std::memory_order_seq_cst) { value.store((__bridge void *)cls, order); }
};
struct AnrEncodeHook {
    AtomicClass cls;
    std::atomic<IMP> original{NULL};
};
static AnrEncodeHook slots[8];

@interface AnrOwnerLifetime : NSObject {
@public
    std::atomic<bool> resetPending, originalDirty;
    IMP original;
}
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic, assign) void *owner;
@property(nonatomic, assign) Class hookClass;
@end

@implementation AnrOwnerLifetime
- (id)init {
    self = [super init];
    if (self) {
        resetPending.store(false);
        originalDirty.store(false);
    }
    return self;
}
- (void)dealloc {
    fsr4_anr_release_owner((__bridge void *)_device, _owner);
}
@end

static void logHook(const char *message, Class cls) {
    fprintf(stderr, "[anr-fg] %s %s\n", message, cls ? class_getName(cls) : "");
    const char *path = getenv("FSR4_HOOK_LOG");
    if (path && *path) {
        if (FILE *file = fopen(path, "a")) {
            fprintf(file, "[anr-fg] %s %s\n", message, cls ? class_getName(cls) : "");
            fclose(file);
        }
    }
}

static IMP findOriginal(Class cls) {
    for (Class current = cls; current; current = class_getSuperclass(current)) {
        for (auto &slot : slots) {
            if (slot.cls.load(std::memory_order_acquire) == current) return slot.original.load();
        }
    }
    return NULL;
}

static bool pendingReset(Class cls) {
    for (AnrOwnerLifetime *life in owners.allObjects) {
        if (life->resetPending.load(std::memory_order_acquire) && life.hookClass == cls) return true;
    }
    return false;
}

static void setEncode(Class cls, IMP original, IMP replacement) {
    SEL sel = @selector(encodeToCommandBuffer:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP current = method_getImplementation(m);
    if (current != original && current != (IMP)encode && current != (IMP)resetNativeOnce) {
        logHook("foreign FG encode retained; no competing swizzle", cls);
        return;
    }
    if (current == replacement) return;
    class_addMethod(cls, sel, original, method_getTypeEncoding(m));
    method_setImplementation(class_getInstanceMethod(cls, sel), replacement);
}

static bool presentationActive() { return selectedMode.load() == 2; }
static id<MTLLibrary> presentationLibrary(id<MTLDevice> device) {
    const char *root = getenv("FSR4_BOTTLE_ASSETS") ?: getenv("FSR4_ROOT");
    if (!root || !*root) return nil;
    NSString *path = [[NSString stringWithUTF8String:root] stringByAppendingPathComponent:@"build/anr_helpers_ui_v2.metallib"];
    NSError *err = nil;
    return fsr4_anr_helpers(device, path, &err);
}
static constexpr auto releaseExtraTicket = fsr4_anr_release_extra_ticket;
static constexpr auto reportPresentStall = fsr4_anr_report_present_stall;
static constexpr auto onPresentEvent = fsr4_anr_on_present_event;
using PresentTicket = uint64_t;
#include "extra_presentation.h"

// ---------- Mode & Settings Control ----------

extern "C" int fsr4_anr_in_extra_present(void) {
    return g_inExtraPresent ? 1 : 0;
}

extern "C" int fsr4_anr_is_selected(void) {
    return selectedMode.load(std::memory_order_acquire) != 0 ? 1 : 0;
}

extern "C" int fsr4_anr_selected_mode(void) {
    return selectedMode.load(std::memory_order_acquire);
}

extern "C" int fsr4_anr_multiplier(void) {
    const int m = selectedMode.load(std::memory_order_acquire);
    return m == 2 ? 3 : (m == 1 ? 2 : 1);
}

extern "C" void fsr4_anr_refresh_settings(void) {
    @autoreleasepool {
        std::lock_guard<std::mutex> refresh(settingsMutex);
        fsr4_fg::Mode mode = fsr4_fg::Mode::MetalFX;
        if (const char *env = getenv("FSR4_FG")) fsr4_fg::parse_mode(env, mode);
        auto path = fsr4_fg::settings_path(getenv("FSR4_ROOT"), getenv("FSR4_FG_SETTINGS"));
        if (!path.empty()) {
            const auto saved = fsr4_fg::read_settings(path);
            if (saved.valid) mode = saved.mode;
        }
        const int want = (int)mode;
        const int before = selectedMode.load(std::memory_order_acquire);
        if (before != want) {
            if (want == 0) {
                std::lock_guard<std::mutex> lock(methodMutex);
                for (AnrOwnerLifetime *life in owners.allObjects) {
                    if (life->originalDirty.load()) life->resetPending.store(true, std::memory_order_release);
                }
                for (auto &slot : slots) {
                    Class cls = slot.cls.load();
                    if (cls) setEncode(cls, slot.original.load(), (IMP)resetNativeOnce);
                }
                selectedMode.store(0, std::memory_order_release);
            }
            fsr4_anr_mode_changed(want);
            if (want != 0) {
                std::lock_guard<std::mutex> lock(methodMutex);
                for (auto &slot : slots) {
                    Class cls = slot.cls.load();
                    if (cls) setEncode(cls, slot.original.load(), (IMP)encode);
                }
                selectedMode.store(want, std::memory_order_release);
            }
            logHook(want == 2 ? "ANR 3x selected; FG method replaced"
                              : want == 1 ? "ANR 2x selected; FG method replaced"
                                          : "MetalFX selected; restoring native FG methods", Nil);
        }
        if (want == 0) {
            {
                std::lock_guard<std::mutex> lock(methodMutex);
                for (auto &slot : slots) {
                    Class cls = slot.cls.load();
                    if (!cls) continue;
                    if (method_getImplementation(class_getInstanceMethod(cls, @selector(encodeToCommandBuffer:))) == (IMP)resetNativeOnce
                        && !pendingReset(cls)) {
                        setEncode(cls, slot.original.load(), slot.original.load());
                    }
                }
            }
            fsr4_anr_publish_passthrough();
        }
    }
}

#include "anr_frame.h"

static int replace(id object, id command, id originalCommand) {
    id<MTLFXFrameInterpolatorBase> fg = object;
    if (selectedMode.load(std::memory_order_acquire) == 2 && fg.colorTexture.device) {
        ensurePresentHooks(fg.colorTexture.device, originalCommand);
        retireCompletedM4SlotsForDevice(fg.colorTexture.device);
    }
    return encodeInterpolation(object, command, [objc_getAssociatedObject(object, distortionKey) boolValue], false);
}

static void nativeFrame(AnrOwnerLifetime *life, IMP original, id self, SEL selector, id command) {
    (void)life;
    ((void(*)(id, SEL, id))original)(self, selector, command);
}

static void resetNativeOnce(id self, SEL selector, id command) {
    @autoreleasepool {
        AnrOwnerLifetime *life = objc_getAssociatedObject(self, lifetimeKey);
        IMP original = life && life->original ? life->original : findOriginal(object_getClass(self));
        if (!original) return;
        if (life && !life->resetPending.load(std::memory_order_acquire)
            && !life->originalDirty.load(std::memory_order_acquire)) {
            nativeFrame(life, original, self, selector, command);
            return;
        }
        id<MTLFXFrameInterpolatorBase> fg = self;
        const BOOL previous = fg.shouldResetHistory;
        bool reset = false;
        if (life) {
            reset = life->resetPending.exchange(false, std::memory_order_acq_rel);
            reset |= life->originalDirty.exchange(false, std::memory_order_acq_rel);
        }
        if (reset) fg.shouldResetHistory = YES;
        nativeFrame(life, original, self, selector, command);
        fg.shouldResetHistory = previous;
        if (selectedMode.load(std::memory_order_acquire) == 0) {
            std::lock_guard<std::mutex> lock(methodMutex);
            Class cls = life.hookClass ?: object_getClass(self);
            if (selectedMode.load() == 0 && !pendingReset(cls)) setEncode(cls, original, original);
        }
    }
}

static void encode(id self, SEL selector, id command) {
    @autoreleasepool {
        IMP original = findOriginal(object_getClass(self));
        if (!original) {
            logHook("original FG encode unavailable", object_getClass(self));
            return;
        }
        if (selectedMode.load(std::memory_order_acquire) == 0) {
            resetNativeOnce(self, selector, command);
            return;
        }
        AnrOwnerLifetime *life = objc_getAssociatedObject(self, lifetimeKey);
        id sampled = command;
        int result = replace(self, sampled, command);
        if (result == 1) {
            if (life) life->originalDirty.store(true, std::memory_order_release);
            return;
        }
        if (result != 2 && life) fsr4_anr_invalidate_owner((__bridge void *)life.device, (__bridge void *)self);
        id<MTLFXFrameInterpolatorBase> fg = self;
        const BOOL previous = fg.shouldResetHistory;
        bool reset = result == 2;
        if (life) {
            reset |= life->resetPending.exchange(false, std::memory_order_acq_rel);
            reset |= life->originalDirty.exchange(false, std::memory_order_acq_rel);
        }
        if (reset) fg.shouldResetHistory = YES;
        ((void(*)(id, SEL, id))original)(self, selector, sampled);
        fg.shouldResetHistory = previous;
    }
}

static void remember(id object, id descriptor, id<MTLDevice> device) {
    if (!object) return;
    AnrOwnerLifetime *life = [AnrOwnerLifetime new];
    life.device = device;
    life.owner = (__bridge void *)object;
    objc_setAssociatedObject(object, lifetimeKey, life, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BOOL distortion = NO;
    SEL sel = sel_registerName("isDistortionTextureEnabled");
    if ([descriptor respondsToSelector:sel]) distortion = ((BOOL(*)(id, SEL))objc_msgSend)(descriptor, sel);
    objc_setAssociatedObject(object, distortionKey, @(distortion), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    std::lock_guard<std::mutex> lock(methodMutex);
    if (!owners) owners = [NSHashTable weakObjectsHashTable];
    [owners addObject:life];
    Class cls = object_getClass(object);
    for (auto &slot : slots) {
        if (slot.cls.load() == cls) {
            life.hookClass = cls;
            life->original = slot.original.load();
            return;
        }
    }
    Method method = class_getInstanceMethod(cls, @selector(encodeToCommandBuffer:));
    if (!method) return;
    IMP current = method_getImplementation(method);
    if (current == (IMP)encode || current == (IMP)resetNativeOnce) {
        for (Class parent = class_getSuperclass(cls); parent; parent = class_getSuperclass(parent)) {
            for (auto &slot : slots) {
                if (slot.cls.load() == parent) {
                    life.hookClass = parent;
                    life->original = slot.original.load();
                    return;
                }
            }
        }
        return;
    }
    for (auto &slot : slots) {
        if (!slot.cls.load()) {
            life.hookClass = cls;
            life->original = current;
            slot.original.store(current);
            slot.cls.store(cls, std::memory_order_release);
            if (selectedMode.load() != 0) setEncode(cls, current, (IMP)encode);
            logHook(selectedMode.load() != 0 ? "hooked encode" : "native FG encode", cls);
            return;
        }
    }
    logHook("FG class table full; original retained", cls);
}

static id newFG(id self, SEL selector, id device) {
    id object = ((id(*)(id, SEL, id))originalNew)(self, selector, device);
    fsr4_anr_refresh_settings();
    remember(object, self, device);
    return object;
}

static id newFG4(id self, SEL selector, id device, id compiler) {
    id object = ((id(*)(id, SEL, id, id))originalNew4)(self, selector, device, compiler);
    fsr4_anr_refresh_settings();
    remember(object, self, device);
    return object;
}

__attribute__((constructor)) static void initializeFG() {
    @autoreleasepool {
        if (getenv("FSR4_GLOBAL_MODE")) {
            NSString *support = [NSHomeDirectory() stringByAppendingPathComponent:
                @"Library/Application Support/fsr4-native-macos"];
            if (getenv("FSR4_BOTTLE_ASSETS")) support = @(getenv("FSR4_ROOT"));
            NSString *runtime = [support stringByAppendingPathComponent:@"ANR/current"];
            if (!getenv("FSR4_ANR_RUNTIME")) {
                if (![NSFileManager.defaultManager isReadableFileAtPath:
                      [runtime stringByAppendingPathComponent:@"manifest.json"]]) return;
                setenv("FSR4_ANR_RUNTIME", runtime.stringByResolvingSymlinksInPath.fileSystemRepresentation, 0);
            }
            NSString *settings = [support stringByAppendingPathComponent:@"dist/crossover/fg-settings.conf"];
            setenv("FSR4_FG_SETTINGS", settings.fileSystemRepresentation, 0);
        }
        Class cls = objc_getClass("MTLFXFrameInterpolatorDescriptor");
        if (!cls) {
            logHook("FG descriptor unavailable", Nil);
            return;
        }
        Method method = class_getInstanceMethod(cls, @selector(newFrameInterpolatorWithDevice:));
        if (method) {
            originalNew = method_getImplementation(method);
            method_setImplementation(method, (IMP)newFG);
        }
        method = class_getInstanceMethod(cls, @selector(newFrameInterpolatorWithDevice:compiler:));
        if (method) {
            originalNew4 = method_getImplementation(method);
            method_setImplementation(method, (IMP)newFG4);
        }
        fsr4_anr_refresh_settings();
        auto queue = dispatch_queue_create("org.fsr4mac.fg-control", DISPATCH_QUEUE_SERIAL);
        settingsTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(settingsTimer, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                                  500 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(settingsTimer, ^{ fsr4_anr_refresh_settings(); });
        dispatch_resume(settingsTimer);
        logHook("descriptor hooks ready", cls);
    }
}
