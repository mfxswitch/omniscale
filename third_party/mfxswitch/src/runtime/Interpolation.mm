// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/message.h>
#include "RuntimeInternal.h"
#include "Attach.h"
#include <memory>
#include <atomic>
#include <chrono>
#include <map>

namespace {
const MFXSwitchPresentation *presentation() {
    auto fg = mfxruntime::currentInterpolation();
    return fg && fg->presentation && fg->multiplier() == 3 ? fg->presentation : nullptr;
}
bool presentationActive() { return presentation() != nullptr; }

// Completion can arrive after a bundled implementation gave way to a provider.
struct PresentTicket {
    const MFXSwitchPresentation *owner;
    uint64_t value;
};
int onPresentEvent(void *device, void **texture, double *step, PresentTicket *ticket) {
    ticket->owner = presentation();
    return ticket->owner ? ticket->owner->onPresent(device, texture, step, &ticket->value) : 0;
}
void releaseExtraTicket(PresentTicket ticket, int presented) {
    ticket.owner->releaseTicket(ticket.value, presented);
}
void reportPresentStall(void *device, double seconds) {
    if (auto p = presentation()) p->reportStall(device, seconds);
}
void logHook(const char *, Class) {}

id<MTLLibrary> presentationLibrary(id<MTLDevice> device) {
    // A standalone runtime has no model resources or provider-specific metallib.
    NSString *source = @R"msl(
#include <metal_stdlib>
using namespace metal;
struct PresentVert { float4 pos [[position]]; float2 uv; };
vertex PresentVert anr_present_vs(uint vid [[vertex_id]]) {
    float2 uv = float2((vid << 1u) & 2u, vid & 2u);
    return {float4(uv * 2.0f - 1.0f, 0.0f, 1.0f), float2(uv.x, 1.0f - uv.y)};
}
fragment float4 anr_present_fs(PresentVert in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    return float4(src.sample(s, in.uv).rgb, 1.0f);
}
)msl";
    return [device newLibraryWithSource:source options:nil error:nil];
}
#include "../../hook/extra_presentation.h"

struct Stream {
    id<MTLDevice> device;
    bool metal4, distortion, dirty = false;
    const MFXSwitchInterpolationAPI *active = nullptr;
    void *state = nullptr;

    Stream(id desc, id dev, bool modern) : device(dev), metal4(modern) {
        SEL sel = sel_registerName("isDistortionTextureEnabled");
        distortion = [desc respondsToSelector:sel] && ((BOOL(*)(id, SEL))objc_msgSend)(desc, sel);
    }
    ~Stream() { clear(); }
    void clear() {
        if (state) active->releaseState(state);
        state = nullptr;
        active = nullptr;
    }

    void encode(id<MTLFXFrameInterpolatorBase> fg, id buffer, mfxruntime::Encode original) {
        auto api = mfxruntime::currentInterpolation();
        auto mode = api ? api->multiplier() : 1;
        if (active != api) clear();
        auto result = MFXSwitchUseSystem;
        if (mode == 2 || (mode == 3 && api->presentation)) {
            if (mode == 3) ensurePresentHooks(device, buffer);
            MFXSwitchInterpolationFrame frame = {
                sizeof(frame), (__bridge void *)device, (__bridge void *)fg, (__bridge void *)buffer,
                metal4, distortion, bool(!active || fg.shouldResetHistory), mode == 3, {}
            };
            active = api;
            result = api->encode(&frame, &state);
            if (result == MFXSwitchGenerated) {
                dirty = true;
                return;
            }
        }
        if (result != MFXSwitchPriming) clear();
        bool force = (dirty || result == MFXSwitchPriming) && !fg.shouldResetHistory;
        dirty = false;
        if (force) fg.shouldResetHistory = YES;
        if (mode == 1 && api && api->observeSystemEncode) {
            MFXSwitchInterpolationFrame frame = {
                sizeof(frame), (__bridge void *)device, (__bridge void *)fg, (__bridge void *)buffer,
                metal4, distortion, bool(fg.shouldResetHistory), false, {}
            };
            struct Native { id object; mfxruntime::Encode encode; } native{fg, original};
            api->observeSystemEncode(&frame, [](void *context, void *command) {
                auto call = static_cast<Native *>(context);
                call->encode(call->object, @selector(encodeToCommandBuffer:), (__bridge id)command);
            }, &native);
        } else {
            if (mode == 1 && api && api->observeSystem) api->observeSystem();
            original(fg, @selector(encodeToCommandBuffer:), buffer);
        }
        if (force) fg.shouldResetHistory = NO;
    }
};

typedef id (*Create)(id, SEL, id) __attribute__((ns_returns_retained));
typedef id (*Create4)(id, SEL, id, id) __attribute__((ns_returns_retained));
Create originalCreate;
Create4 originalCreate4;

id create(id self, SEL cmd, id device) __attribute__((ns_returns_retained)) {
    id fg = originalCreate(self, cmd, device);
    mfxruntime::attach<Stream>(fg, self, device, false);
    return fg;
}
id create4(id self, SEL cmd, id device, id compiler) __attribute__((ns_returns_retained)) {
    id fg = originalCreate4(self, cmd, device, compiler);
    mfxruntime::attach<Stream>(fg, self, device, true);
    return fg;
}
}

void mfxruntime::installInterpolationHooks() {
    Class cls = MTLFXFrameInterpolatorDescriptor.class;
    if (Method m = class_getInstanceMethod(cls, @selector(newFrameInterpolatorWithDevice:))) {
        originalCreate = reinterpret_cast<Create>(method_getImplementation(m));
        method_setImplementation(m, reinterpret_cast<IMP>(create));
    }
    if (Method m = class_getInstanceMethod(cls, @selector(newFrameInterpolatorWithDevice:compiler:))) {
        originalCreate4 = reinterpret_cast<Create4>(method_getImplementation(m));
        method_setImplementation(m, reinterpret_cast<IMP>(create4));
    }
}
