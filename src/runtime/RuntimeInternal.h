// SPDX-License-Identifier: MIT
#pragma once
#include "MFXSwitchProvider.h"
#include <cstring>
#include <set>
#include <string_view>

namespace mfxruntime {
struct Route {
    const MFXSwitchProviderAPI *api = nullptr;
    uint32_t index = 0;
};
Route currentRoute();
void installHooks();
void installInterpolationHooks();
inline const MFXSwitchInterpolationAPI *interpolation(const MFXSwitchProviderAPI *api) {
    return api && api->structSize >= offsetof(MFXSwitchProviderAPI, interpolation) + sizeof(api->interpolation)
        ? api->interpolation : nullptr;
}
inline const MFXSwitchDenoisingAPI *denoising(const MFXSwitchProviderAPI *api) {
    return api && api->structSize >= offsetof(MFXSwitchProviderAPI, denoising) + sizeof(api->denoising)
        ? api->denoising : nullptr;
}
inline bool valid(const MFXSwitchProviderAPI *api) {
    if (!api || api->structSize < offsetof(MFXSwitchProviderAPI, interpolation) ||
        api->abiVersion != MFXSWITCH_PROVIDER_ABI) return false;
    auto fg = interpolation(api);
    if (fg) {
        if (fg->structSize < sizeof(*fg) || !fg->multiplier || !fg->encode || !fg->releaseState) return false;
        auto p = fg->presentation;
        if (p && (!p->onPresent || !p->releaseTicket || !p->reportStall)) return false;
    }
    auto dn = denoising(api);
    if (dn && (dn->structSize < sizeof(*dn) || !dn->encode || !dn->releaseState)) return false;
    if (!api->modelCount) return fg || dn;
    if (!api->models || !api->defaultModel || !api->encode || !api->releaseState) return false;
    std::set<std::string_view> ids;
    for (uint32_t i = 0; i < api->modelCount; ++i) {
        const auto &m = api->models[i];
        if (!m.identifier || !*m.identifier || !m.name || !*m.name ||
            !strcmp(m.identifier, "system") || !ids.insert(m.identifier).second) return false;
    }
    return true;
}

const MFXSwitchInterpolationAPI *currentInterpolation();
const MFXSwitchDenoisingAPI *currentDenoising();
#if !TARGET_OS_IOS
MFXSwitchProviderInfo *defaultProvider();
const MFXSwitchProviderAPI *openProvider(const MFXSwitchProviderInfo *info);
#endif
}
