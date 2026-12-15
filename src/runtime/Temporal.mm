// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#include "RuntimeInternal.h"
#include "Attach.h"

namespace {
using mfxruntime::Route;
using mfxruntime::Encode;
typedef id (*Create)(id, SEL, id) __attribute__((ns_returns_retained));
typedef id (*Create4)(id, SEL, id, id) __attribute__((ns_returns_retained));

struct NativeEncode {
    id<MTLFXTemporalScaler> scaler;
    Encode original;

    void run(id buffer, bool reset) const {
        bool force = reset && !scaler.reset;
        if (force) scaler.reset = YES;
        original(scaler, @selector(encodeToCommandBuffer:), buffer);
        if (force) scaler.reset = NO;
    }
};

struct Stream {
    id descriptor;
    bool metal4;
    Route active;
    void *state = nullptr;

    Stream(id desc, id, bool modern) : descriptor([desc copy]), metal4(modern) {}
    ~Stream() { clear(); }
    void clear() {
        if (state) active.api->releaseState(state);
        state = nullptr;
        active = {};
    }

    void encode(id<MTLFXTemporalScaler> scaler, id buffer, Encode original) {
        NativeEncode native{scaler, original};
        Route next = mfxruntime::currentRoute();
        bool changed = next.api != active.api || next.index != active.index;
        bool wasReplaced = active.api != nullptr;
        if (changed) clear();
        if (next.api) {
            active = next;
            MFXSwitchTemporalFrame frame = {
                sizeof(frame), (__bridge void *)descriptor, (__bridge void *)scaler,
                (__bridge void *)buffer, metal4, bool(changed || scaler.reset),
                [](void *context, void *command, bool reset) {
                    static_cast<NativeEncode *>(context)->run((__bridge id)command, reset);
                }, &native
            };
            if (next.api->encode(next.index, &frame, &state)) return;
            clear();
        }
        // Apple missed frames while a provider was active. Reset its history
        // once and preserve the game's own reset flag.
        native.run(buffer, wasReplaced);
    }
};

#if !TARGET_OS_IOS
struct DenoisedStream {
    id descriptor;
    bool metal4;
    const MFXSwitchDenoisingAPI *active = nullptr;
    void *state = nullptr;

    DenoisedStream(id desc, id, bool modern) : descriptor([desc copy]), metal4(modern) {}
    ~DenoisedStream() { clear(); }
    void clear() {
        if (state) active->releaseState(state);
        active = nullptr;
        state = nullptr;
    }

    void encode(id<MTLFXTemporalDenoisedScalerBase> scaler, id buffer, Encode original) {
        auto next = mfxruntime::currentDenoising();
        bool wasReplaced = active != nullptr;
        if (next != active) clear();
        if (next) {
            MFXSwitchDenoisedFrame frame = {
                sizeof(frame), (__bridge void *)descriptor, (__bridge void *)scaler,
                (__bridge void *)buffer, metal4, bool(!active || scaler.shouldResetHistory), {}
            };
            active = next;
            if (next->encode(&frame, &state)) return;
            clear();
        }
        // The native denoiser's history is stale only after a replaced frame.
        bool force = wasReplaced && !scaler.shouldResetHistory;
        if (force) scaler.shouldResetHistory = YES;
        original(scaler, @selector(encodeToCommandBuffer:), buffer);
        if (force) scaler.shouldResetHistory = NO;
    }
};
#endif

// Each descriptor family needs its own original factory implementations.
template<class T>
struct Factories {
    static inline Create original;
    static inline Create4 original4;

    static id create(id self, SEL cmd, id device) __attribute__((ns_returns_retained)) {
        id scaler = original(self, cmd, device);
        mfxruntime::attach<T>(scaler, self, device, false);
        return scaler;
    }
    static id create4(id self, SEL cmd, id device, id compiler) __attribute__((ns_returns_retained)) {
        id scaler = original4(self, cmd, device, compiler);
        mfxruntime::attach<T>(scaler, self, device, true);
        return scaler;
    }
    static void install(Class cls, SEL classic, SEL modern) {
        if (Method m = class_getInstanceMethod(cls, classic)) {
            original = reinterpret_cast<Create>(method_getImplementation(m));
            method_setImplementation(m, reinterpret_cast<IMP>(create));
        }
        if (Method m = class_getInstanceMethod(cls, modern)) {
            original4 = reinterpret_cast<Create4>(method_getImplementation(m));
            method_setImplementation(m, reinterpret_cast<IMP>(create4));
        }
    }
};
}

// The class and interned selector have the same identity in every image.
// Reserve ownership before discovery, including during deferred initialization.
static const void *ownershipKey() {
    return sel_registerName("mfxswitch_process_runtime_owner");
}

bool mfxruntime::claimRuntime() {
    Class cls = MTLFXTemporalScalerDescriptor.class;
    @synchronized (cls) {
        if (objc_getAssociatedObject(cls, ownershipKey())) {
            NSLog(@"MFXSwitch: another runtime already initialized. This copy will stay inactive.");
            return false;
        }
        objc_setAssociatedObject(cls, ownershipKey(), cls, OBJC_ASSOCIATION_ASSIGN);
        return true;
    }
}

void mfxruntime::releaseUnusedRuntime() {
    Class cls = MTLFXTemporalScalerDescriptor.class;
    @synchronized (cls) {
        objc_setAssociatedObject(cls, ownershipKey(), nil, OBJC_ASSOCIATION_ASSIGN);
    }
}

void mfxruntime::installHooks() {
    Factories<Stream>::install(MTLFXTemporalScalerDescriptor.class,
        @selector(newTemporalScalerWithDevice:), @selector(newTemporalScalerWithDevice:compiler:));
#if !TARGET_OS_IOS
    Factories<DenoisedStream>::install(MTLFXTemporalDenoisedScalerDescriptor.class,
        @selector(newTemporalDenoisedScalerWithDevice:), @selector(newTemporalDenoisedScalerWithDevice:compiler:));
#endif
}
