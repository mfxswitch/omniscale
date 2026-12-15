// SPDX-License-Identifier: MIT
// macOS provider ABI. Providers never install hooks.
#pragma once
#include "MFXSwitchRuntime.h"

#ifdef __cplusplus
extern "C" {
#endif

#define MFXSWITCH_PROVIDER_ABI 2u
// Optional default-only route for manager modes outside the public catalog.
// Earlier runtimes treat this out-of-range value as system MetalFX.
#define MFXSWITCH_MANAGED_MODEL (UINT32_MAX - 1u)

typedef struct MFXSwitchTemporalFrame {
    uint32_t structSize;
    // Borrowed Objective-C objects. Do not retain the scaler or commit the buffer.
    void *descriptor, *scaler, *commandBuffer;
    bool metal4, reset;
    // Optional tail for a managed mode that delegates to the game's scaler.
    // Synchronous only. Call once and return true when used.
    void (*encodeSystem)(void *context, void *commandBuffer, bool reset);
    void *context;
} MFXSwitchTemporalFrame;

// Optional 3x extension. Called on the presentation thread. Return 0 for
// ordinary presentation, 1 to insert a retained texture after this drawable,
// or 2 for the real frame. The runtime releases each accepted ticket once.
typedef struct MFXSwitchPresentation {
    int (*onPresent)(void *device, void **texture, double *stepSeconds, uint64_t *ticket);
    void (*releaseTicket)(uint64_t ticket, int presented);
    void (*reportStall)(void *device, double seconds);
} MFXSwitchPresentation;

typedef struct MFXSwitchInterpolationFrame {
    uint32_t structSize;
    // Borrowed for this call only. Never retain the interpolator.
    void *device, *interpolator, *commandBuffer;
    bool metal4, distortion, reset, extraPresentation;
} MFXSwitchInterpolationFrame;

typedef enum MFXSwitchInterpolationResult {
    MFXSwitchUseSystem = 0,     // invalidate provider history
    MFXSwitchGenerated = 1,     // replaces the system encode
    MFXSwitchPriming = 2        // retain history, run system with reset
} MFXSwitchInterpolationResult;

typedef struct MFXSwitchInterpolationAPI {
    uint32_t structSize;
    // Fast, thread-safe query. 1 = system, 2 = standard, 3 = extra presentation.
    uint32_t (*multiplier)(void);
    MFXSwitchInterpolationResult (*encode)(const MFXSwitchInterpolationFrame *frame, void **state);
    void (*releaseState)(void *state);
    const MFXSwitchPresentation *presentation; // optional for 2x
    // Optional activity notification when the manager selects native MetalFX.
    void (*observeSystem)(void);
} MFXSwitchInterpolationAPI;

// Combined denoising and upscaling. All objects are borrowed for this call.
// descriptor is a copy of MTLFXTemporalDenoisedScalerDescriptor. Read the
// current textures and transforms from the MTLFXTemporalDenoisedScalerBase.
// Never retain the scaler or commit the game's command buffer.
typedef struct MFXSwitchDenoisedFrame {
    uint32_t structSize;
    void *descriptor, *scaler, *commandBuffer;
    bool metal4, reset;
} MFXSwitchDenoisedFrame;

typedef struct MFXSwitchDenoisingAPI {
    uint32_t structSize;
    // Write the complete output and return true, or return false before
    // encoding any work to run the original denoised scaler instead.
    bool (*encode)(const MFXSwitchDenoisedFrame *frame, void **state);
    void (*releaseState)(void *state);
} MFXSwitchDenoisingAPI;

typedef struct MFXSwitchProviderAPI {
    uint32_t structSize, abiVersion;
    // This table, array and all strings must remain immutable for process lifetime.
    const MFXSwitchModel *models;
    uint32_t modelCount;
    // Called on the rendering thread only while following this implementation.
    // Return a catalog index, MFXSWITCH_MANAGED_MODEL or UINT32_MAX for MetalFX.
    uint32_t (*defaultModel)(void);
    // Each scaler starts with NULL state. False means no commands were submitted.
    // A gap or change of model releases state and forces reset on the next frame.
    bool (*encode)(uint32_t model, const MFXSwitchTemporalFrame *frame, void **state);
    void (*releaseState)(void *state);
    // Optional tail. Providers without ordinary upscaling leave its fields zero.
    const MFXSwitchInterpolationAPI *interpolation;
    // Optional, independent of the ordinary upscaler model catalog.
    const MFXSwitchDenoisingAPI *denoising;
} MFXSwitchProviderAPI;

typedef const MFXSwitchProviderAPI *(*MFXSwitchProviderEntry)(uint32_t abi, const char *directory);
// Export only this entry point from the provider dylib. Copy directory if needed.
__attribute__((visibility("default")))
const MFXSwitchProviderAPI *mfxswitch_get_provider(uint32_t abi, const char *directory);

// Static integrations can register one table before initialization.
bool MFXSwitchRegisterBundledModels(const MFXSwitchProviderAPI *api);

#ifdef __cplusplus
}
#endif
