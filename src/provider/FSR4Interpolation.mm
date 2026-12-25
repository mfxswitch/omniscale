// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include "../common/fsr4_fg_settings.h"
#include "../../hook/fsr4_channels.h"
#include <algorithm>
#include <atomic>
#include <mutex>
#include "FrameGeneratorPlugin.h"

extern "C" id fsr4_fg_monitor(void);
extern "C" id fsr4_fg_begin(id, id, id, bool);
extern "C" void fsr4_fg_end(id, id, id, unsigned);
extern "C" void fsr4_provider_native_fg(void);

namespace {
std::mutex transition;
dispatch_source_t timer;
std::atomic<const MFXSwitchFrameGenerator *> generator{nullptr};
std::atomic<uint32_t> factor{1};
// Set once the loaded ANR build supports 3x. Its image stays mapped.
std::atomic<const MFXSwitchInterpolationAPI *> anr{nullptr};
bool anrSelected = false;
fsr4_fg::Generator anrImage;
std::string selection;

// Runs at startup, then only on the timer.
void refresh(const std::string &path, const std::string &link) {
    auto saved = fsr4_fg::read_settings(path);
    const bool wantsANR = saved.valid && saved.mode != fsr4_fg::Mode::MetalFX;
    // Keep the requested mode on disk. ANR activates once its plugin is assembled.
    const auto key = wantsANR ? fsr4_fg::anr_key(link) : saved.valid ? saved.generator : std::string{};
    const uint32_t wanted = key.empty() ? 1 : wantsANR ? uint32_t(fsr4_fg::multiplier(saved.mode)) : 2;
    const auto next = key + ":" + std::to_string(wanted) + (wantsANR ? ":anr" : "");
    if (next == selection) return;
    // Loading can call arbitrary initializers. Never hold transition across dlopen.
    NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:@FSR4_SUPPORT_PATH];
    fsr4_fg::Generator image;
    if (wantsANR && !key.empty()) {
        // Presentation tickets belong to one image. A running game keeps the
        // build it loaded, and the next launch uses a new import.
        if (!anrImage.api) anrImage = fsr4_fg::load_generator(root, key, true);
        image = anrImage;
    } else if (!key.empty()) {
        image = fsr4_fg::load_generator(root, key);
    }
    std::lock_guard guard(transition);
    selection = next;
    const auto record = image.select ? image.select(OMNISCALE_ANR_VERSION, wanted) : nullptr;
    if (!image.select && anrImage.select) anrImage.select(OMNISCALE_ANR_VERSION, 1);
    if (record) anr.store(record);
    anrSelected = image.api && wantsANR;
    generator.store(image.api);
    // Without a matching private interface, ANR is an ordinary 2x generator.
    factor.store(!image.api ? 1 : record && record->presentation ? wanted : 2);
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
    id monitor;
    const MFXSwitchFrameGenerator *plugin;
    void *pluginState = nullptr;
    ~Stream() { if (pluginState) plugin->releaseState(pluginState); }
};

MFXSwitchInterpolationResult encode(const MFXSwitchInterpolationFrame *frame, void **state) {
    if (!frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchInterpolationFrame, extraPresentation) || !state || !frame->device ||
        !frame->interpolator || !frame->commandBuffer) return MFXSwitchUseSystem;
    std::lock_guard guard(transition);
    auto plugin = generator.load();
    if (*state && static_cast<Stream *>(*state)->plugin != plugin) {
        delete static_cast<Stream *>(*state);
        *state = nullptr;
    }
    // A manager change between the runtime query and encode must never submit
    // a third frame without the presentation hooks installed.
    if (!plugin || (factor.load() == 3 && !frame->extraPresentation)) return MFXSwitchUseSystem;
    if (!*state) {
        objc_setAssociatedObject((__bridge id)frame->interpolator, &nativeMonitorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        *state = new Stream{(__bridge id)frame->device, fsr4_fg_monitor(), plugin};
    }
    auto stream = static_cast<Stream *>(*state);
    id command = (__bridge id)frame->commandBuffer;
    id sampled = fsr4_fg_begin(stream->monitor, command, stream->device, frame->metal4);
    MFXSwitchInterpolationFrame input{};
    memcpy(&input, frame, std::min<size_t>(frame->structSize, sizeof(input)));
    input.structSize = sizeof(input);
    input.reset |= !stream->pluginState;
    input.commandBuffer = (__bridge void *)sampled;
    auto result = plugin->encode(&input, &stream->pluginState);
    const auto record = anrSelected ? anr.load() : nullptr;
    unsigned source = result == MFXSwitchPriming ? 0 : result != MFXSwitchGenerated ? 4 :
        !anrSelected ? 5 : record && record->multiplier() == 3 ? 3 : 2;
    fsr4_fg_end(stream->monitor, command, sampled, source);
    return result;
}

// Forward to the image that issued the ticket, even after a mode change.
const MFXSwitchPresentation presentation = {
    sizeof(presentation),
    [](void *device, void **texture, double *step, uint64_t *ticket) {
        auto record = anr.load();
        return record ? record->presentation->onPresent(device, texture, step, ticket) : 0;
    },
    [](uint64_t ticket, int presented) { if (auto record = anr.load()) record->presentation->releaseTicket(ticket, presented); },
    [](void *device, double seconds) { if (auto record = anr.load()) record->presentation->reportStall(device, seconds); }
};
}

const MFXSwitchInterpolationAPI *fsr4_provider_interpolation(const char *directory) {
    @autoreleasepool {
        NSString *manifest = [[NSString stringWithUTF8String:directory] stringByAppendingPathComponent:@"manifest.json"];
        NSData *data = [NSData dataWithContentsOfFile:manifest];
        id info = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![info isKindOfClass:NSDictionary.class] || ![info[@"overrides"] isKindOfClass:NSArray.class] ||
            ![info[@"overrides"] containsObject:@"frame-generation"]) return nullptr;
        NSString *support = [NSHomeDirectory() stringByAppendingPathComponent:@FSR4_SUPPORT_PATH];
        static const std::string link = [support stringByAppendingPathComponent:@"FrameGenerators/" OMNISCALE_ANR_LINK].fileSystemRepresentation;
        static const auto path = fsr4_fg::settings_path(support.fileSystemRepresentation, nullptr);
        refresh(path, link);
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                                  500 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{ @autoreleasepool { refresh(path, link); } });
        dispatch_resume(timer);
        static const MFXSwitchInterpolationAPI api = {
            sizeof(api), [] { return factor.load(); }, encode,
            [](void *state) { delete static_cast<Stream *>(state); }, &presentation, fsr4_provider_native_fg, observeSystemEncode
        };
        return &api;
    }
}
