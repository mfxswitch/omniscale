// SPDX-License-Identifier: MIT
// FSR4Mac supplies the model table. The provider runtime supplies activation.
#include "../../third_party/mfxswitch/src/runtime/ABI3Layout.h"
#include "../live/mfxswitch_models.h"
#include "FSR4Plugins.h"
#include <cstring>
#include <mutex>
#include <string>
#include <unistd.h>

extern "C" void fsr4_provider_start(void);
extern "C" int fsr4_provider_mode(void);
extern "C" bool fsr4_provider_encode(int profile, const MFXSwitchTemporalFrame *, void **state);
extern "C" bool fsr4_plugin_encode(const MFXSwitchUpscalerAPI *, int profile, const MFXSwitchTemporalFrame *, void **state);
extern "C" void fsr4_provider_release(void *state);

const MFXSwitchInterpolationAPI *fsr4_provider_interpolation(const char *directory);

namespace fsr4_live_bridge {
const char *providerRoot = nullptr;
}

namespace {
// Keep built-in indices stable. A valid plugin for the same model replaces
// that implementation for this process. Missing plugins leave it untouched.
using Catalog = std::vector<fsr4_plugins::Implementation>;
const Catalog *catalog;
constexpr int pluginProfile = 1000;

const Catalog *buildCatalog(const char *directory) {
    auto entries = new Catalog;
    for (const auto &entry : models) entries->push_back({&entry.model, nullptr});
    for (auto plugin : fsr4_plugins::load(directory)) {
        uint32_t i = 0;
        while (i < modelCount && strcmp(plugin.model->identifier, models[i].model.identifier)) ++i;
        if (i < modelCount) (*entries)[i] = plugin;
        else entries->push_back(plugin);
    }
    return entries;
}

const MFXSwitchProviderModel *catalogModel(uint32_t index) {
    return index < catalog->size() ? (*catalog)[index].model : nullptr;
}

uint32_t defaultModel() {
    int profile = fsr4_provider_mode();
    if (profile >= pluginProfile) return profile - pluginProfile;
    for (uint32_t i = 0; i < modelCount; ++i)
        if (models[i].profile == profile) return i;
    return MFXSWITCH_MANAGED_MODEL;
}

bool encode(uint32_t index, const MFXSwitchTemporalFrame *frame, void **state) {
    if ((index >= catalog->size() && index != MFXSWITCH_MANAGED_MODEL) ||
        !state || !frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, reset) ||
        !frame->descriptor || !frame->scaler || !frame->commandBuffer) return false;
    if (index != MFXSWITCH_MANAGED_MODEL) {
        auto plugin = (*catalog)[index].api;
        if (plugin) return fsr4_plugin_encode(plugin, index < modelCount ? models[index].profile : 0, frame, state);
    }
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

// Resolve saved IDs only against this launch's snapshot. A newly installed
// plugin cannot change the catalog of an already running game.
extern "C" int fsr4_plugin_mode(const char *modelID) {
    for (uint32_t i = 0; i < catalog->size(); ++i)
        if (!strcmp(modelID, catalogModel(i)->identifier)) return pluginProfile + int(i);
    return -1; // system MetalFX
}

const MFXSwitchProviderAPI *mfxswitch_get_provider(uint32_t abi, const char *directory) {
    if (abi != MFXSWITCH_PROVIDER_ABI || !directory || *directory != '/') return nullptr;
    // The registered provider sits beside the relocatable runtime.
    std::string candidate = std::string(directory) + "/../NativeRuntime";
    if (access((candidate + "/build/runtime-msl-v1").c_str(), R_OK)) return nullptr;
    static const std::string root = candidate;
    if (candidate != root) return nullptr;
    static std::once_flag once;
    std::call_once(once, [directory] {
        fsr4_live_bridge::providerRoot = root.c_str();
        catalog = buildCatalog(directory);
        fsr4_provider_start();
    });
    static const MFXSwitchProviderAPI api = {
        sizeof(api), MFXSWITCH_PROVIDER_ABI, catalogModel, uint32_t(catalog->size()),
        defaultModel, encode, fsr4_provider_release, fsr4_provider_interpolation(directory), nullptr
    };
    return &api;
}
