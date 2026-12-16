// SPDX-License-Identifier: MIT
// Test-only stand-in for a separate image containing the game's static SDK.
#include "MFXSwitchRuntime.h"

extern "C" bool initializeGameRuntime() {
    MFXSwitchInitialize();
    MFXSwitchInitialize();
    return MFXSwitchSelectModel(MFXSWITCH_MODEL_DEFAULT);
}
