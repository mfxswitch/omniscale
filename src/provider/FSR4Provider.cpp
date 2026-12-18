// SPDX-License-Identifier: MIT
// OmniScale supplies the model table. The provider runtime supplies activation.
#include "../../third_party/mfxswitch/src/runtime/ABI3Layout.h"
#include "FSR4Plugins.h"
#include <cstring>
#include <mutex>
#include <string>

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
using Catalog = std::vector<fsr4_plugins::Implementation>;
const Catalog *catalog;
constexpr int pluginProfile = 1000;

// Legacy manager preferences and activity records use these numeric labels.
// They do not reserve catalog slots or supply renderers.
int activityProfile(const char *id) {
    if (!strcmp(id, "mfx.amd.fsr.4.1.2")) return 5;
    if (!strcmp(id, "mfx.amd.fsr.4.1.1")) return 2;
    if (!strcmp(id, "fsr.4.1.2.rg")) return 7;
    if (!strcmp(id, "fsr.4.1.1.rg")) return 4;
    return 0;
}

const MFXSwitchProviderModel *catalogModel(uint32_t index) {
    return index < catalog->size() ? (*catalog)[index].model : nullptr;
}

uint32_t defaultModel() {
    int profile = fsr4_provider_mode();
    if (profile >= pluginProfile) return profile - pluginProfile;
    // ModeUnmanaged means no saved selection. Explicit Lite still uses profile 5.
    if (profile == 0) {
        for (uint32_t i = 0; i < catalog->size(); ++i)
            if (!(*catalog)[i].experimental && !strcmp(catalogModel(i)->identifier, "mfx.amd.fsr.4.1.2")) return i;
    } else if (profile > 0) {
        for (uint32_t i = 0; i < catalog->size(); ++i)
            if (activityProfile(catalogModel(i)->identifier) == profile) return i;
    }
    return MFXSWITCH_MANAGED_MODEL;
}

bool encode(uint32_t index, const MFXSwitchTemporalFrame *frame, void **state) {
    if ((index >= catalog->size() && index != MFXSWITCH_MANAGED_MODEL) ||
        !state || !frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, reset) ||
        !frame->descriptor || !frame->scaler || !frame->commandBuffer) return false;
    if (index != MFXSWITCH_MANAGED_MODEL) {
        const auto &plugin = (*catalog)[index];
        return fsr4_plugin_encode(plugin.api, activityProfile(plugin.model->identifier), frame, state);
    }
    if (frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, context) || !frame->encodeSystem)
        return false;
    int mode = fsr4_provider_mode();
    // A saved FSR choice can be unavailable in this process's snapshot.
    return fsr4_provider_encode(mode < 0 ? mode : -1, frame, state);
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
    static const std::string root = directory;
    if (root != directory) return nullptr;
    static std::once_flag once;
    std::call_once(once, [directory] {
        fsr4_live_bridge::providerRoot = root.c_str();
        catalog = new Catalog(fsr4_plugins::load(directory));
        fsr4_provider_start();
    });
    static const MFXSwitchProviderAPI api = {
        sizeof(api), MFXSWITCH_PROVIDER_ABI, catalogModel, uint32_t(catalog->size()),
        defaultModel, encode, fsr4_provider_release, fsr4_provider_interpolation(directory), nullptr
    };
    return &api;
}
