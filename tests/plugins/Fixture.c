// SPDX-License-Identifier: MIT
// An executable marker makes unintended loads in the manager observable.
#include "MFXSwitchPlugin.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

__attribute__((constructor)) static void opened(void) {
    fprintf(stderr, "executed %s\n", PLUGIN_ID);
}

static const MFXSwitchPluginContext *host;
static bool encode(const MFXSwitchTemporalFrame *frame, void **stream) {
    if (!frame->reset || *stream) return false;
    size_t size = 123;
    if (host->weight(host->context, "undeclared", &size) || size) return false;
#ifdef WEIGHT_SHA
    const void *bytes = host->weight(host->context, WEIGHT_SHA, &size);
    if (!bytes || size != 4 || memcmp(bytes, "test", 4)) return false;
#endif
    *stream = malloc(1);
    return *stream != NULL;
}

const MFXSwitchUpscalerAPI *mfxswitch_get_upscaler(uint32_t abi, const MFXSwitchPluginContext *context) {
    if (abi != MFXSWITCH_UPSCALER_ABI || context->structSize < MFXSWITCH_FIELD_END(MFXSwitchPluginContext, weight) ||
        context->resourceDirectory[0] != '/') return NULL;
    host = context;
    static const MFXSwitchUpscalerAPI api = {
#ifdef SHORT_API
        MFXSWITCH_FIELD_END(MFXSwitchUpscalerAPI, modelID),
#else
        sizeof(api),
#endif
        MFXSWITCH_UPSCALER_ABI, PLUGIN_ID, MODEL_ID, encode, free
    };
    return &api;
}
