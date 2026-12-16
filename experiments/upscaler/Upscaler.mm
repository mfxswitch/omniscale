// SPDX-License-Identifier: MIT
#include "Plugin.h"
#include "../../hook/fsr4_temporal_input.h"
#include <mutex>
#include <string>
#include <unistd.h>

extern "C" void fsr4_live_select_global_profile(int);
namespace fsr4_live_bridge {
const char *providerRoot = nullptr;
}

namespace {
#ifdef SPIKE_LITE
constexpr int profile = 7;
constexpr auto identifier = "fsr.4.1.2.rg";
#else
constexpr int profile = 4;
constexpr auto identifier = "fsr.4.1.1.rg";
#endif

struct Stream {
    Fsr4TemporalInput input{};
    id<MTLDevice> device;
    void *owner;
    Stream(id<MTLDevice> dev, const MFXSwitchTemporalFrame &frame)
        : device(dev), owner(frame.scaler) {
        fsr4_prepare_scaler((__bridge id)owner, (__bridge id)frame.descriptor, &input);
    }
    ~Stream() { fsr4_release_live_owner((__bridge void *)device, owner); }
};

bool encode(const MFXSwitchTemporalFrame *frame, void **state) {
    if (!state || !frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, reset) ||
        !frame->descriptor || !frame->commandBuffer) return false;
    id<MTLFXTemporalScaler> scaler = (__bridge id)frame->scaler;
    auto device = scaler.colorTexture.device;
    if (!device) return false;
    if (!*state) *state = new Stream(device, *frame);
    auto stream = static_cast<Stream *>(*state);
    static std::mutex lock;
    std::lock_guard guard(lock);
    fsr4_live_select_global_profile(profile);
    return fsr4_encode_scaler(scaler, (__bridge id)frame->commandBuffer, &stream->input, frame->reset);
}
}

const UpscalerV1 *get_upscaler_v1(uint32_t abi, const char *resources) {
    if (abi != 1 || !resources || *resources != '/' ||
        access((std::string(resources) + "/Graphs/runtime-msl-v1").c_str(), R_OK)) return nullptr;
    static const std::string root(resources);
    if (root != resources) return nullptr;
    static std::once_flag once;
    std::call_once(once, [] { fsr4_live_bridge::providerRoot = root.c_str(); });
    static const UpscalerV1 api = {1, identifier, encode,
        [](void *state) { delete static_cast<Stream *>(state); }};
    return &api;
}
