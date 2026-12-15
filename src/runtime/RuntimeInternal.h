// SPDX-License-Identifier: MIT
#pragma once
#include "MFXSwitchProvider.h"
#include <memory>
#include <vector>

namespace mfxruntime {
// Stable runtime-owned snapshots. Borrow only the immutable strings and callbacks.
struct Provider : MFXSwitchProviderAPI {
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
bool claimRuntime();
void releaseUnusedRuntime();
void installHooks();
void installInterpolationHooks();
const MFXSwitchInterpolationAPI *currentInterpolation();
const MFXSwitchDenoisingAPI *currentDenoising();
#if !TARGET_OS_IOS
MFXSwitchProviderInfo *defaultProvider();
using ProviderReader = std::unique_ptr<Provider> (*)(const MFXSwitchProviderAPI *);
std::unique_ptr<Provider> openProvider(const MFXSwitchProviderInfo *info, ProviderReader read);
#endif
}
