// SPDX-License-Identifier: MIT
#include "../runtime/MFXSwitchProvider.h"
#include "../../hook/fsr4_temporal_input.h"
#include "../live/mfxswitch_models.h"
#include <array>
#include <cstring>
#include <mutex>
#include <string>
#include <unistd.h>
#ifdef MFXSWITCH_LAUNCHER
#include <dlfcn.h>
#include <cstdlib>
#endif

#ifdef MFXSWITCH_SWIFTPM
extern "C" NSString *MFXSwitchPackageResources(void);
#endif
extern "C" void fsr4_live_select_global_profile(int);

namespace fsr4_live_bridge {
const char *providerRoot = nullptr;
}

namespace {
constexpr auto catalog = [] {
    std::array<MFXSwitchModel, std::size(models)> entries{};
    for (size_t i = 0; i < entries.size(); ++i) entries[i] = models[i].model;
    return entries;
}();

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

bool encode(uint32_t index, const MFXSwitchTemporalFrame *frame, void **state) {
    if (index >= catalog.size() || !frame || !state || frame->structSize < sizeof(*frame)) return false;
    id<MTLFXTemporalScaler> scaler = (__bridge id)frame->scaler;
    auto device = scaler.colorTexture.device;
    if (!device) return false;
    if (!*state) *state = new Stream(device, *frame);
    auto stream = static_cast<Stream *>(*state);
    static std::mutex lock;
    std::lock_guard guard(lock);
    fsr4_live_select_global_profile(models[index].profile);
    return fsr4_encode_scaler(scaler, (__bridge id)frame->commandBuffer, &stream->input, frame->reset);
}

uint32_t modelIndex(const char *id) {
    for (uint32_t i = 0; i < catalog.size(); ++i)
        if (!strcmp(catalog[i].identifier, id)) return i;
    return UINT32_MAX;
}

uint32_t recommended() {
    static const uint32_t index = [] {
#ifdef MFXSWITCH_LAUNCHER
        if (const char *id = std::getenv("MFXSWITCH_BUNDLED_DEFAULT")) {
            // Only the bundled default changes. The runtime still follows a provider.
            if (!strcmp(id, "system")) return uint32_t(UINT32_MAX);
            auto preferred = modelIndex(id);
            if (preferred != UINT32_MAX) return preferred;
        }
#endif
        return modelIndex(TARGET_OS_IOS ? "int8-lite-lossy" : "mfx.amd.fsr.4.1.2");
    }();
    return index;
}
}

const MFXSwitchProviderAPI *bundledFSR4() {
    @autoreleasepool {
#ifdef MFXSWITCH_LAUNCHER
        Dl_info image{};
        if (!dladdr((const void *)&bundledFSR4, &image) || !image.dli_fname) return nullptr;
        NSString *lib = @(image.dli_fname).stringByResolvingSymlinksInPath.stringByDeletingLastPathComponent;
        NSString *folder = [lib.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Resources"];
#elif defined(MFXSWITCH_SWIFTPM)
        NSString *folder = MFXSwitchPackageResources();
#else
        NSString *folder = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"MFXSwitch"];
#endif
        if (!folder || access([folder stringByAppendingPathComponent:@"Graphs/runtime-msl-v1"].fileSystemRepresentation, R_OK))
            return nullptr;
        static const std::string root = folder.fileSystemRepresentation;
        fsr4_live_bridge::providerRoot = root.c_str();
        static const MFXSwitchProviderAPI api = {
            sizeof(api), MFXSWITCH_PROVIDER_ABI, catalog.data(), uint32_t(catalog.size()), recommended,
            encode, [](void *state) { delete static_cast<Stream *>(state); }, nullptr, nullptr
        };
        return &api;
    }
}
