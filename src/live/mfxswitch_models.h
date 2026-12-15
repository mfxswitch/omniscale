#pragma once
#include "../runtime/MFXSwitchRuntime.h"
#include <iterator>

namespace {
struct Entry {
    int profile;
    MFXSwitchModel model;
};
// Public IDs are independent of the runtime profile names.
constexpr Entry models[] = {
#ifndef MFXSWITCH_BUNDLED_FSR4
    {5, {sizeof(MFXSwitchModel), "mfx.amd.fsr.4.1.2", "FSR 4 Lite", nullptr}},
#endif
    {2, {sizeof(MFXSwitchModel), "mfx.amd.fsr.4.1.1", "FSR 4 Full", nullptr}},
#ifndef MFXSWITCH_BUNDLED_FSR4
    {7, {sizeof(MFXSwitchModel), "fsr.4.1.2.rg", "FSR 4 Lite RG", "mfx.amd.fsr.4.1.2"}},
#endif
    {4, {sizeof(MFXSwitchModel), "fsr.4.1.1.rg", "FSR 4 Full RG", "mfx.amd.fsr.4.1.1"}},
};
constexpr uint32_t modelCount = std::size(models);
inline const MFXSwitchModel *getModel(uint32_t index) {
    return index < modelCount ? &models[index].model : nullptr;
}
}
