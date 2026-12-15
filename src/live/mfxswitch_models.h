#pragma once
#include "../runtime/MFXSwitchRuntime.h"

namespace {
struct Entry {
    int profile;
    MFXSwitchModel model;
};
// Public IDs are independent of the runtime profile names.
constexpr Entry models[] = {
#ifndef MFXSWITCH_BUNDLED_FSR4
    {5, {"mfx.amd.fsr.4.1.2", "FSR 4 Lite", nullptr}},
#endif
    {2, {"mfx.amd.fsr.4.1.1", "FSR 4 Full", nullptr}},
#ifndef MFXSWITCH_BUNDLED_FSR4
    {7, {"int8-lite-lossy", "FSR 4 Lite RG", "mfx.amd.fsr.4.1.2"}},
#endif
    {4, {"lossy2", "FSR 4 Full RG", "mfx.amd.fsr.4.1.1"}},
};
}
