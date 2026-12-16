// SPDX-License-Identifier: MIT
// Experimental, one upscaler per image. No provider activation or hooks.
#pragma once
#include "MFXSwitchProvider.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t abi;
    const char *modelID;
    bool (*encode)(const MFXSwitchTemporalFrame *frame, void **state);
    void (*releaseState)(void *state);
} UpscalerV1;

typedef const UpscalerV1 *(*GetUpscaler)(uint32_t abi, const char *resources);
__attribute__((visibility("default")))
const UpscalerV1 *get_upscaler_v1(uint32_t abi, const char *resources);

#ifdef __cplusplus
}
#endif
