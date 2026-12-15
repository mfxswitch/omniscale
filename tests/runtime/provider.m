// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#include "MFXSwitchProvider.h"
#include <stdlib.h>
#include <assert.h>

static const MFXSwitchProviderModel models[] = {
    {sizeof(MFXSwitchProviderModel), "mfx.amd.fsr.4.1.1", "External Full", NULL}, {sizeof(MFXSwitchProviderModel), "custom", "External variant", NULL}
};

static const MFXSwitchProviderModel *getModel(uint32_t index) {
    return index < sizeof(models) / sizeof(models[0]) ? &models[index] : NULL;
}

static uint32_t current(void) { return getenv("MFX_TEST_SYSTEM") ? UINT32_MAX : 1; }
static bool encode(uint32_t model, const MFXSwitchTemporalFrame *frame, void **state) {
    assert(frame->structSize >= MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, reset) && frame->descriptor && frame->scaler);
    int *output = (int *)[(NSValue *)frame->commandBuffer pointerValue];
    *output = 100 + model + 10 * frame->reset + 20 * frame->metal4;
    if (!*state) *state = malloc(1);
    return !getenv("MFX_TEST_FAIL");
}

static bool denoise(const MFXSwitchDenoisedFrame *frame, void **state) {
    assert(frame->structSize >= MFXSWITCH_FIELD_END(MFXSwitchDenoisedFrame, reset) && frame->descriptor && frame->scaler);
    int *output = (int *)[(NSValue *)frame->commandBuffer pointerValue];
    *output = 200 + 10 * frame->reset + 20 * frame->metal4;
    if (!*state) *state = malloc(1);
    return !getenv("MFX_TEST_FAIL");
}

const MFXSwitchProviderAPI *mfxswitch_get_provider(uint32_t abi, const char *directory) {
    setenv(getenv("MFX_TEST_ONCE") ? "MFX_TEST_TWICE" : "MFX_TEST_ONCE", "1", 1);
    static const MFXSwitchProviderAPI api = {offsetof(MFXSwitchProviderAPI, interpolation), MFXSWITCH_PROVIDER_ABI, getModel, 2, current, encode, free, NULL, NULL};
    static const MFXSwitchProviderAPI truncated = {.structSize = 8, .abiVersion = MFXSWITCH_PROVIDER_ABI};
    static const MFXSwitchDenoisingAPI dn = {sizeof(dn), denoise, free};
    static const MFXSwitchProviderAPI onlyDN = {
        .structSize = sizeof(onlyDN), .abiVersion = MFXSWITCH_PROVIDER_ABI, .denoising = &dn
    };
    if (getenv("MFX_TEST_DENOISE")) return &onlyDN;
    if (getenv("MFX_TEST_INVALID")) return &truncated;
    assert(directory && *directory == '/');
    return abi == api.abiVersion ? &api : NULL;
}

__attribute__((constructor)) static void loaded(void) { setenv("MFX_TEST_LOADED", "1", 1); }
