// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include "../common/fsr4_fg_settings.h"
#include "../anr/anr_live.h"
#include "../../hook/anr_frame.h"
#include "../../hook/fsr4_channels.h"
#include <atomic>
#include <mutex>

extern "C" id fsr4_fg_monitor(void);
extern "C" id fsr4_fg_begin(id, id, id, bool);
extern "C" void fsr4_fg_end(id, id, id, unsigned);
extern "C" int fsr4_anr_is_3x_active(void);
extern "C" void fsr4_provider_native_fg(void);

namespace fsr4_live_bridge {
const char *anrRuntime = nullptr;
}

namespace {
std::atomic<int> mode{0};
std::mutex transition;
dispatch_source_t timer;

void refresh(const std::string &path, const std::string &manifest) {
    auto saved = fsr4_fg::read_settings(path);
    // Keep the requested mode on disk. Only activate ANR while its import is readable.
    int next = saved.valid && saved.mode != fsr4_fg::Mode::MetalFX && !access(manifest.c_str(), R_OK)
        ? int(saved.mode) : 0;
    if (next == mode.load()) return;
    std::lock_guard guard(transition);
    fsr4_anr_mode_changed(next);
    mode.store(next);
}

// Keep native timing independent from ANR history. A new ANR stream
// detaches this monitor so a late GPU completion cannot cross modes.
char nativeMonitorKey;
void observeSystemEncode(const MFXSwitchInterpolationFrame *frame,
                         void (*original)(void *, void *), void *context) {
    id fg = (__bridge id)frame->interpolator;
    id command = (__bridge id)frame->commandBuffer;
    id monitor = objc_getAssociatedObject(fg, &nativeMonitorKey);
    if (!monitor) {
        monitor = fsr4_fg_monitor();
        objc_setAssociatedObject(fg, &nativeMonitorKey, monitor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id sampled = fsr4_fg_begin(monitor, command, (__bridge id)frame->device, frame->metal4);
    original(context, (__bridge void *)sampled);
    fsr4_fg_end(monitor, command, sampled, 1);
}

struct Stream {
    id device;
    void *owner;
    id monitor;
    ~Stream() { fsr4_anr_release_owner((__bridge void *)device, owner); }
};

MFXSwitchInterpolationResult encode(const MFXSwitchInterpolationFrame *frame, void **state) {
    if (!frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchInterpolationFrame, extraPresentation) || !state || !frame->device ||
        !frame->interpolator || !frame->commandBuffer) return MFXSwitchUseSystem;
    std::lock_guard guard(transition);
    // A manager change between the runtime query and encode must never submit
    // a third frame without the presentation hooks installed.
    if (!mode.load() || (mode.load() == 2 && !frame->extraPresentation)) return MFXSwitchUseSystem;
    if (!*state) {
        objc_setAssociatedObject((__bridge id)frame->interpolator, &nativeMonitorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        *state = new Stream{(__bridge id)frame->device, frame->interpolator, fsr4_fg_monitor()};
    }
    auto stream = static_cast<Stream *>(*state);
    id command = (__bridge id)frame->commandBuffer;
    id sampled = fsr4_fg_begin(stream->monitor, command, stream->device, frame->metal4);
    int result = encodeInterpolation((__bridge id)frame->interpolator, sampled, frame->distortion, frame->reset);
    unsigned source = result == 1 ? (fsr4_anr_is_3x_active() ? 3 : 2) : result == 2 ? 0 : 4;
    fsr4_fg_end(stream->monitor, command, sampled, source);
    return result == 1 ? MFXSwitchGenerated : result == 2 ? MFXSwitchPriming : MFXSwitchUseSystem;
}
}

int fsr4_anr_selected_mode() { return mode.load(); }
int fsr4_anr_multiplier() { return fsr4_fg::multiplier(fsr4_fg::Mode(mode.load())); }

const MFXSwitchInterpolationAPI *fsr4_provider_interpolation(const char *directory) {
    @autoreleasepool {
        NSString *manifest = [[NSString stringWithUTF8String:directory] stringByAppendingPathComponent:@"manifest.json"];
        NSData *data = [NSData dataWithContentsOfFile:manifest];
        id info = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![info isKindOfClass:NSDictionary.class] || ![info[@"overrides"] isKindOfClass:NSArray.class] ||
            ![info[@"overrides"] containsObject:@"frame-generation"]) return nullptr;
        NSString *support = [NSHomeDirectory() stringByAppendingPathComponent:@FSR4_SUPPORT_PATH];
        static const std::string runtime = [support stringByAppendingPathComponent:@"ANR/current"].fileSystemRepresentation;
        static const std::string anrManifest = runtime + "/manifest.json";
        fsr4_live_bridge::anrRuntime = runtime.c_str();
        static const auto path = fsr4_fg::settings_path(support.fileSystemRepresentation, nullptr);
        refresh(path, anrManifest);
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                                  500 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{ refresh(path, anrManifest); });
        dispatch_resume(timer);
        static const MFXSwitchPresentation presentation = {
            sizeof(presentation),
            fsr4_anr_on_present_event, fsr4_anr_release_extra_ticket, fsr4_anr_report_present_stall
        };
        static const MFXSwitchInterpolationAPI api = {
            sizeof(api), [] { return uint32_t(fsr4_anr_multiplier()); }, encode,
            [](void *state) { delete static_cast<Stream *>(state); }, &presentation, fsr4_provider_native_fg, observeSystemEncode
        };
        return &api;
    }
}
