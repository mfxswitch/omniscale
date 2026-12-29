// SPDX-License-Identifier: MIT
#pragma once
#include "MFXSwitchProvider.h"
#define MFXSWITCH_FRAME_GENERATOR_ABI 1u
#ifdef __cplusplus
extern "C" {
#endif
// Engine-integrated 2x generator. The user can switch generators while a game
// runs, so every callback must work at any point in the process lifetime.
#pragma clang assume_nonnull begin

// What a stream is about to use. Metal objects are borrowed for the call.
// The render resolution is left out because games can change it every frame.
typedef struct MFXSwitchFrameGeneratorSetup {
    uint32_t structSize;
    void *device;                       // id<MTLDevice>
    uint32_t outputWidth, outputHeight;
    uint32_t colorFormat, depthFormat, motionFormat, outputFormat; // MTLPixelFormat
    bool metal4;                        // command buffers are MTL4CommandBuffer
    uint8_t reserved[7];
} MFXSwitchFrameGeneratorSetup;

typedef struct MFXSwitchFrameGeneratorFrame {
    uint32_t structSize;
    // Borrowed for this call only. Never retain the interpolator.
    void *device, *interpolator, *commandBuffer;
    bool metal4, distortion, reset;
    uint8_t reserved[5];                // opaque, ignore the contents
} MFXSwitchFrameGeneratorFrame;

typedef struct MFXSwitchFrameGenerator {
    uint32_t structSize, abiVersion;
    const char *identifier;
    // Render thread, serialized. A stream starts with NULL state and reset set.
    MFXSwitchInterpolationResult (*encode)(const MFXSwitchFrameGeneratorFrame *, void * _Nullable * _Nonnull state);
    // Called on fallback, a switch or destruction. The GPU may still be using
    // command buffers encoded with this state.
    void (*releaseState)(void *);
    // Optional tail, may be NULL or absent. Compile shaders and load resources
    // here. It runs on a background thread and may block, while the previous
    // generator or MetalFX keeps drawing. encode is only called for a setup
    // after prepare returned true for it. Return false if it is unsupported.
    // Calls are serialized, but encode can run at the same time for another
    // setup. A setup can be prepared again after a switch, so return quickly
    // when it is still ready. The game may never encode with it.
    bool (* _Nullable prepare)(const MFXSwitchFrameGeneratorSetup *);
} MFXSwitchFrameGenerator;
typedef const MFXSwitchFrameGenerator * _Nullable (*MFXSwitchFrameGeneratorEntry)(uint32_t);
__attribute__((visibility("default")))
const MFXSwitchFrameGenerator * _Nullable mfxswitch_get_frame_generator(uint32_t abi);
#pragma clang assume_nonnull end
#ifdef __cplusplus
}
#endif
