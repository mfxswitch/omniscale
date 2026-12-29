// SPDX-License-Identifier: MIT
// ANR as a frame generator plugin. OmniScale ships this code without a model.
// The manager adds the converted runtime when the user supplies the release.
#import <Foundation/Foundation.h>
#import <MetalFX/MetalFX.h>
#import <objc/message.h>
#include "anr_live.h"
#include "fsr4_fg_settings.h"
#include "../../hook/anr_frame.h"
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchFrameGenerator.h"
#include "../provider/ANRPluginPrivate.h"
#include <atomic>
#include <dlfcn.h>
#include <mutex>
#include <string>

extern "C" int fsr4_anr_is_3x_active(void);

namespace fsr4_live_bridge {
const char *providerRoot = nullptr, *anrRuntime = nullptr;
}

namespace {
std::atomic<int> mode{0}; // fsr4_fg::Mode

bool locate() {
    // Never destroyed. Calls can arrive while the process exits.
    static const auto &root = *new std::string([] {
        Dl_info image = {};
        if (!dladdr((void *)&mfxswitch_get_frame_generator, &image)) return std::string{};
        NSString *contents = @(image.dli_fname).stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        return std::string([contents stringByAppendingPathComponent:@"Resources"].fileSystemRepresentation);
    }());
    static const auto &runtime = *new std::string(root + "/runtime");
    fsr4_live_bridge::providerRoot = root.c_str();
    fsr4_live_bridge::anrRuntime = runtime.c_str();
    return !root.empty() && !access((runtime + "/manifest.json").c_str(), R_OK);
}

void select(int next) {
    static auto &lock = *new std::mutex;
    std::lock_guard guard(lock);
    if (mode.load() == next) return;
    fsr4_anr_mode_changed(next);
    mode.store(next);
}

struct State {
    id device;
    void *owner;
    ~State() { fsr4_anr_release_owner((__bridge void *)device, owner); }
};

MFXSwitchInterpolationResult encode(const MFXSwitchFrameGeneratorFrame *frame, void **state) {
    if (!frame || frame->structSize < sizeof(*frame) || !state ||
        !frame->device || !frame->interpolator || !frame->commandBuffer || !mode.load() ||
        (mode.load() == 2 && !frame->reserved[0])) return MFXSwitchUseSystem;
    if (!*state) *state = new State{(__bridge id)frame->device, frame->interpolator};
    int result = encodeInterpolation((__bridge id)frame->interpolator, (__bridge id)frame->commandBuffer,
                                     frame->distortion, frame->reset);
    return result == 1 ? MFXSwitchGenerated : result == 2 ? MFXSwitchPriming : MFXSwitchUseSystem;
}
void release(void *state) { delete static_cast<State *>(state); }

bool prepare(const MFXSwitchFrameGeneratorSetup *setup) {
    @autoreleasepool {
        const int encoding = colorEncoding(MTLPixelFormat(setup->outputFormat));
        return encoding >= 0 && fsr4_anr_prepare(setup->device, setup->outputWidth, setup->outputHeight,
                                                  setup->outputFormat, encoding);
    }
}
}

int fsr4_anr_selected_mode() { return mode.load(); }
int fsr4_anr_multiplier() { return fsr4_fg::multiplier(fsr4_fg::Mode(mode.load())); }

const MFXSwitchFrameGenerator *mfxswitch_get_frame_generator(uint32_t abi) {
    @autoreleasepool {
        if (abi != MFXSWITCH_FRAME_GENERATOR_ABI || !locate()) return nullptr;
        select(1);
        static const MFXSwitchFrameGenerator api = {
            sizeof(api), MFXSWITCH_FRAME_GENERATOR_ABI, "org.omniscale.anr", encode, release, prepare
        };
        return &api;
    }
}

const MFXSwitchInterpolationAPI *omniscale_anr_select(uint32_t version, uint32_t multiplier) {
    if (version != OMNISCALE_ANR_VERSION || multiplier < 1 || multiplier > 3) return nullptr;
    select(int(multiplier) - 1);
    static const MFXSwitchPresentation presentation = {
        sizeof(presentation), fsr4_anr_on_present_event, fsr4_anr_release_extra_ticket, fsr4_anr_report_present_stall
    };
    static const MFXSwitchInterpolationAPI api = {
        sizeof(api), [] { return !mode.load() ? 1u : fsr4_anr_is_3x_active() ? 3u : 2u; },
        [](const MFXSwitchInterpolationFrame *frame, void **state) {
            return encode(reinterpret_cast<const MFXSwitchFrameGeneratorFrame *>(frame), state);
        }, release, &presentation, nullptr, nullptr
    };
    return &api;
}
