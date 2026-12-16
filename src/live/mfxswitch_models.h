#pragma once
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include <iterator>

namespace {
struct Entry {
    int profile;
    MFXSwitchProviderModel model;
};
// Public IDs are independent of the runtime profile names.
constexpr Entry models[] = {
#if !defined(MFXSWITCH_BUNDLED_FSR4) || defined(MFXSWITCH_IOS_LITE)
    {5, {sizeof(MFXSwitchProviderModel), "mfx.amd.fsr.4.1.2", "FSR 4 Lite", nullptr}},
#endif
    {2, {sizeof(MFXSwitchProviderModel), "mfx.amd.fsr.4.1.1", "FSR 4 Full", nullptr}},
#if !defined(MFXSWITCH_BUNDLED_FSR4) || defined(MFXSWITCH_IOS_LITE)
    {7, {sizeof(MFXSwitchProviderModel), "fsr.4.1.2.rg", "FSR 4 Lite RG", "mfx.amd.fsr.4.1.2"}},
#endif
    {4, {sizeof(MFXSwitchProviderModel), "fsr.4.1.1.rg", "FSR 4 Full RG", "mfx.amd.fsr.4.1.1"}},
};
constexpr uint32_t modelCount = std::size(models);
inline const MFXSwitchProviderModel *getModel(uint32_t index) {
    return index < modelCount ? &models[index].model : nullptr;
}
}
