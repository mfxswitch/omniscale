// SPDX-License-Identifier: MIT
#pragma once
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchPlugin.h"
#include <vector>

namespace fsr4_plugins {
struct Implementation {
    const MFXSwitchProviderModel *model;
    const MFXSwitchUpscalerAPI *api;
    bool experimental;
};
std::vector<Implementation> load(const char *directory, const char *digest = nullptr);
}
