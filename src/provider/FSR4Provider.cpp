// SPDX-License-Identifier: MIT
// FSR4Mac supplies the model table. The provider runtime supplies activation.
#include "../../third_party/mfxswitch/src/runtime/ABI3Layout.h"
#include "../live/mfxswitch_models.h"
#include <cstring>
#include <mutex>
#include <string>
#include <unistd.h>

extern "C" void fsr4_provider_start(void);
extern "C" int fsr4_provider_mode(void);
extern "C" bool fsr4_provider_encode(int profile, const MFXSwitchTemporalFrame *, void **state);
extern "C" void fsr4_provider_release(void *state);

const MFXSwitchInterpolationAPI *fsr4_provider_interpolation(const char *directory);

namespace fsr4_live_bridge {
const char *providerRoot = nullptr;
}

namespace {
uint32_t defaultModel() {
    int profile = fsr4_provider_mode();
    for (uint32_t i = 0; i < modelCount; ++i)
        if (models[i].profile == profile) return i;
    return MFXSWITCH_MANAGED_MODEL;
}

bool encode(uint32_t index, const MFXSwitchTemporalFrame *frame, void **state) {
    if ((index >= modelCount && index != MFXSWITCH_MANAGED_MODEL) ||
        !state || !frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, reset) ||
        !frame->descriptor || !frame->scaler || !frame->commandBuffer) return false;
    // Selection and encoding share the live bridge's profile state. Another
    // scaler may have captured an earlier route just before a manager change.
    static std::mutex lock;
    std::lock_guard guard(lock);
    if (index == MFXSWITCH_MANAGED_MODEL) {
        if (frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, context) || !frame->encodeSystem) return false;
        int mode = fsr4_provider_mode();
        if (mode >= 0) return false; // changed to a catalog model during selection
        return fsr4_provider_encode(mode, frame, state);
    }
    return fsr4_provider_encode(models[index].profile, frame, state);
}
}

const MFXSwitchProviderAPI *mfxswitch_get_provider(uint32_t abi, const char *directory) {
    if (abi != MFXSWITCH_PROVIDER_ABI || !directory || *directory != '/') return nullptr;
    // The registered provider sits beside the relocatable runtime.
    std::string candidate = std::string(directory) + "/../NativeRuntime";
    if (access((candidate + "/build/runtime-msl-v1").c_str(), R_OK)) return nullptr;
    static const std::string root = candidate;
    if (candidate != root) return nullptr;
    static std::once_flag once;
    std::call_once(once, [] {
        fsr4_live_bridge::providerRoot = root.c_str();
        fsr4_provider_start();
    });
    static const MFXSwitchProviderAPI api = {
        sizeof(api), MFXSWITCH_PROVIDER_ABI, getModel, modelCount,
        defaultModel, encode, fsr4_provider_release, fsr4_provider_interpolation(directory), nullptr
    };
    return &api;
}
