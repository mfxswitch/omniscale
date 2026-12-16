// SPDX-License-Identifier: MIT
#pragma once
#include "MFXSwitchProvider.h"
#include <memory>
#include <vector>

namespace mfxruntime {
// Private C interface between the modeless static SDK and the provider.
// The activation result accepts the same model IDs, NULL and "system" as the game API.
using SelectModel = bool (*)(const char *);
extern "C" __attribute__((visibility("default")))
SelectModel mfxswitch_start_provider_v1(const MFXSwitchProviderAPI *, const char *);
using StartProvider = decltype(&mfxswitch_start_provider_v1);

// Stable runtime-owned snapshots. Borrow only the immutable strings and callbacks.
struct Provider : MFXSwitchProviderAPI {
    SelectModel selectModel = nullptr;
    std::vector<MFXSwitchModel> models;
    MFXSwitchInterpolationAPI fg{};
    MFXSwitchPresentation present{};
    MFXSwitchDenoisingAPI dn{};
};
struct Route {
    const Provider *api = nullptr;
    uint32_t index = 0;
};
Route currentRoute();
bool checkRuntimeOwnership(bool claim);
bool registerBundled(const MFXSwitchProviderAPI *api, void (*install)());
void installHooks();
void installInterpolationHooks();
const MFXSwitchInterpolationAPI *currentInterpolation();
const MFXSwitchDenoisingAPI *currentDenoising();
#if !TARGET_OS_IOS
bool startStandalone(const char *directory);
void loadDefaultProvider();
MFXSwitchProviderInfo *defaultProvider();
using ProviderReader = std::unique_ptr<Provider> (*)(const MFXSwitchProviderAPI *);
std::unique_ptr<Provider> openProvider(const MFXSwitchProviderInfo *info, ProviderReader read,
                                       bool delegateHooks, const char *choice);
#endif
}
