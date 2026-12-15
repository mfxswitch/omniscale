// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include "MFXSwitchProvider.h"

// Keep these entries in sync with manifest.json. The runtime borrows them.
static const MFXSwitchProviderModel models[] = {
    {sizeof(MFXSwitchProviderModel), "com.example.bilinear.scale", "Bilinear", NULL }
};

static const MFXSwitchProviderModel *getModel(uint32_t index) {
    return index < sizeof(models) / sizeof(models[0]) ? &models[index] : NULL;
}

static uint32_t defaultModel(void) { return 0; }

static bool encode(uint32_t index, const MFXSwitchTemporalFrame *frame, void **state) {
    if (index != 0 || !state || !frame ||
        frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, reset) ||
        frame->metal4 || !frame->commandBuffer || !frame->scaler) return false;

    id<MTLFXTemporalScaler> scaler = (__bridge id)frame->scaler;
    id<MTLCommandBuffer> commands = (__bridge id)frame->commandBuffer;
    id<MTLTexture> src = scaler.colorTexture, dst = scaler.outputTexture;

    // This example supports full textures with tracked hazards. Decline the
    // frame before encoding anything if the original scaler should handle it.
    if (!src || !dst || src == dst || scaler.fence ||
        src.textureType != MTLTextureType2D || dst.textureType != MTLTextureType2D ||
        src.pixelFormat != MTLPixelFormatRGBA16Float || dst.pixelFormat != src.pixelFormat ||
        src.width != (scaler.inputContentWidth ?: scaler.inputWidth) ||
        src.height != (scaler.inputContentHeight ?: scaler.inputHeight) ||
        dst.width != scaler.outputWidth || dst.height != scaler.outputHeight ||
        src.hazardTrackingMode == MTLHazardTrackingModeUntracked ||
        dst.hazardTrackingMode == MTLHazardTrackingModeUntracked ||
        !(src.usage & MTLTextureUsageShaderRead) || !(dst.usage & MTLTextureUsageShaderWrite))
        return false;
    if (@available(macOS 27, *)) {
        if (scaler.colorContentOffsetX || scaler.colorContentOffsetY ||
            scaler.outputOffsetX || scaler.outputOffsetY) return false;
    }

    // Replace this kernel with your model. A temporal implementation should
    // discard history when frame->reset is true. Never retain the scaler.
    MPSImageBilinearScale *kernel = (__bridge MPSImageBilinearScale *)*state;
    if (!kernel) {
        if (!MPSSupportsMTLDevice(commands.device)) return false;
        kernel = [[MPSImageBilinearScale alloc] initWithDevice:commands.device];
        if (!kernel) return false;
        *state = (__bridge_retained void *)kernel;
    }
    [kernel encodeToCommandBuffer:commands sourceTexture:src destinationTexture:dst];
    return true; // The game commits its own buffer.
}

static void releaseState(void *state) {
    (void)CFBridgingRelease(state);
}

const MFXSwitchProviderAPI *mfxswitch_get_provider(uint32_t abi, const char *directory) {
    if (abi != MFXSWITCH_PROVIDER_ABI || !directory || directory[0] != '/') return NULL;
    static const MFXSwitchProviderAPI api = {
        .structSize = sizeof(api), .abiVersion = MFXSWITCH_PROVIDER_ABI,
        .getModel = getModel, .modelCount = sizeof(models) / sizeof(models[0]),
        .defaultModel = defaultModel, .encode = encode, .releaseState = releaseState
    };
    return &api;
}
