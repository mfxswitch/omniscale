// SPDX-License-Identifier: MIT
#pragma once
#include "MFXSwitchProvider.h"
#define MFXSWITCH_FRAME_GENERATOR_ABI 1u
#ifdef __cplusplus
extern "C" {
#endif
// Engine-integrated 2x generator. Same borrowing and result contract as the
// provider interpolation API. A stream is serialized and starts with NULL.
// The caller releases non-null state on fallback, switch or destruction.
#pragma clang assume_nonnull begin
typedef struct MFXSwitchFrameGenerator {
    uint32_t structSize, abiVersion;
    const char *identifier;
    MFXSwitchInterpolationResult (*encode)(const MFXSwitchInterpolationFrame *, void * _Nullable * _Nonnull state);
    void (*releaseState)(void *);
} MFXSwitchFrameGenerator;
typedef const MFXSwitchFrameGenerator * _Nullable (*MFXSwitchFrameGeneratorEntry)(uint32_t);
__attribute__((visibility("default")))
const MFXSwitchFrameGenerator * _Nullable mfxswitch_get_frame_generator(uint32_t abi);
#pragma clang assume_nonnull end
#ifdef __cplusplus
}
#endif
