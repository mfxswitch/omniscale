// SPDX-License-Identifier: MIT
// Private build checks for the published LP64 ABI. Do not regenerate this
// baseline from the headers under test. Keep old assertions on extension.
// Update the exact size and member count only after checking the first new
// field starts at or beyond the previous size. Freeze its type and offset too.
#pragma once
#include "MFXSwitchPlugin.h"

#ifdef __cplusplus
#define ABI_ASSERT static_assert
#define ABI_SAME(a, b) __is_same(a, b)
// Catch even an extra field inserted into an internal alignment gap.
#define ABI_MEMBERS(T, ...) \
    [[maybe_unused]] static inline void checkMembers##T(const T &value) { \
        [[maybe_unused]] const auto &[__VA_ARGS__] = value; \
    }
#else
#define ABI_ASSERT _Static_assert
#define ABI_SAME(a, b) __builtin_types_compatible_p(a, b)
#define ABI_MEMBERS(T, ...)
#endif

#define ABI_FIELD(T, field, offset, type) \
    ABI_ASSERT(offsetof(T, field) == offset, #T "." #field " offset changed"); \
    ABI_ASSERT(ABI_SAME(__typeof__(((T *)0)->field), type), #T "." #field " type changed")
#define ABI_RECORD(T, bytes, ...) \
    ABI_ASSERT(sizeof(T) == bytes && __alignof__(T) == 8, #T " layout changed"); \
    ABI_MEMBERS(T, structSize, __VA_ARGS__) \
    ABI_FIELD(T, structSize, 0, uint32_t)

ABI_ASSERT(MFXSWITCH_RUNTIME_ABI == 4 && MFXSWITCH_PROVIDER_ABI == 3, "Review ABI version");
ABI_ASSERT(sizeof(MFXSwitchSource) == 4 && MFXSwitchSourceAutomatic == 0 &&
           MFXSwitchSourceBundled == 1 && MFXSwitchSourceProvider == 2, "Model source ABI");
ABI_ASSERT(sizeof(MFXSwitchInterpolationResult) == 4 && MFXSwitchUseSystem == 0 &&
           MFXSwitchGenerated == 1 && MFXSwitchPriming == 2, "Interpolation result ABI");
ABI_ASSERT(MFXSWITCH_MANAGED_MODEL == UINT32_MAX - 1u, "Managed model ABI");

// Runtime ABI 4 exposes only the three strings. Provider ABI 3 keeps its size prefix.
ABI_ASSERT(sizeof(MFXSwitchModel) == 24 && __alignof__(MFXSwitchModel) == 8, "MFXSwitchModel layout changed");
ABI_MEMBERS(MFXSwitchModel, identifier, name, derivedFrom)
ABI_FIELD(MFXSwitchModel, identifier, 0, const char *);
ABI_FIELD(MFXSwitchModel, name, 8, const char *);
ABI_FIELD(MFXSwitchModel, derivedFrom, 16, const char *);

ABI_RECORD(MFXSwitchProviderModel, 32, identifier, name, derivedFrom);
ABI_FIELD(MFXSwitchProviderModel, identifier, 8, const char *);
ABI_FIELD(MFXSwitchProviderModel, name, 16, const char *);
ABI_FIELD(MFXSwitchProviderModel, derivedFrom, 24, const char *);

ABI_RECORD(MFXSwitchTemporalFrame, 56, descriptor, scaler, commandBuffer, metal4, reset, encodeSystem, context);
ABI_FIELD(MFXSwitchTemporalFrame, descriptor, 8, void *);
ABI_FIELD(MFXSwitchTemporalFrame, scaler, 16, void *);
ABI_FIELD(MFXSwitchTemporalFrame, commandBuffer, 24, void *);
ABI_FIELD(MFXSwitchTemporalFrame, metal4, 32, bool);
ABI_FIELD(MFXSwitchTemporalFrame, reset, 33, bool);
ABI_FIELD(MFXSwitchTemporalFrame, encodeSystem, 40, void (*)(void *, void *, bool));
ABI_FIELD(MFXSwitchTemporalFrame, context, 48, void *);

ABI_RECORD(MFXSwitchDenoisedFrame, 40, descriptor, scaler, commandBuffer, metal4, reset, reserved);
ABI_FIELD(MFXSwitchDenoisedFrame, descriptor, 8, void *);
ABI_FIELD(MFXSwitchDenoisedFrame, scaler, 16, void *);
ABI_FIELD(MFXSwitchDenoisedFrame, commandBuffer, 24, void *);
ABI_FIELD(MFXSwitchDenoisedFrame, metal4, 32, bool);
ABI_FIELD(MFXSwitchDenoisedFrame, reset, 33, bool);
ABI_FIELD(MFXSwitchDenoisedFrame, reserved, 34, uint8_t[6]);

ABI_RECORD(MFXSwitchInterpolationFrame, 40, device, interpolator, commandBuffer, metal4, distortion, reset, extraPresentation, reserved);
ABI_FIELD(MFXSwitchInterpolationFrame, device, 8, void *);
ABI_FIELD(MFXSwitchInterpolationFrame, interpolator, 16, void *);
ABI_FIELD(MFXSwitchInterpolationFrame, commandBuffer, 24, void *);
ABI_FIELD(MFXSwitchInterpolationFrame, metal4, 32, bool);
ABI_FIELD(MFXSwitchInterpolationFrame, distortion, 33, bool);
ABI_FIELD(MFXSwitchInterpolationFrame, reset, 34, bool);
ABI_FIELD(MFXSwitchInterpolationFrame, extraPresentation, 35, bool);
ABI_FIELD(MFXSwitchInterpolationFrame, reserved, 36, uint8_t[4]);

ABI_RECORD(MFXSwitchPresentation, 32, onPresent, releaseTicket, reportStall);
ABI_FIELD(MFXSwitchPresentation, onPresent, 8, int (*)(void *, void **, double *, uint64_t *));
ABI_FIELD(MFXSwitchPresentation, releaseTicket, 16, void (*)(uint64_t, int));
ABI_FIELD(MFXSwitchPresentation, reportStall, 24, void (*)(void *, double));

ABI_RECORD(MFXSwitchInterpolationAPI, 56, multiplier, encode, releaseState, presentation, observeSystem, observeSystemEncode);
ABI_FIELD(MFXSwitchInterpolationAPI, multiplier, 8, uint32_t (*)(void));
ABI_FIELD(MFXSwitchInterpolationAPI, encode, 16, MFXSwitchInterpolationResult (*)(const MFXSwitchInterpolationFrame *, void **));
ABI_FIELD(MFXSwitchInterpolationAPI, releaseState, 24, void (*)(void *));
ABI_FIELD(MFXSwitchInterpolationAPI, presentation, 32, const MFXSwitchPresentation *);
ABI_FIELD(MFXSwitchInterpolationAPI, observeSystem, 40, void (*)(void));
ABI_FIELD(MFXSwitchInterpolationAPI, observeSystemEncode, 48,
          void (*)(const MFXSwitchInterpolationFrame *, void (*)(void *, void *), void *));

ABI_RECORD(MFXSwitchDenoisingAPI, 24, encode, releaseState);
ABI_FIELD(MFXSwitchDenoisingAPI, encode, 8, bool (*)(const MFXSwitchDenoisedFrame *, void **));
ABI_FIELD(MFXSwitchDenoisingAPI, releaseState, 16, void (*)(void *));

ABI_RECORD(MFXSwitchProviderAPI, 64, abiVersion, getModel, modelCount, defaultModel, encode, releaseState, interpolation, denoising);
ABI_FIELD(MFXSwitchProviderAPI, abiVersion, 4, uint32_t);
ABI_FIELD(MFXSwitchProviderAPI, getModel, 8, const MFXSwitchProviderModel *(*)(uint32_t));
ABI_FIELD(MFXSwitchProviderAPI, modelCount, 16, uint32_t);
ABI_FIELD(MFXSwitchProviderAPI, defaultModel, 24, uint32_t (*)(void));
ABI_FIELD(MFXSwitchProviderAPI, encode, 32, bool (*)(uint32_t, const MFXSwitchTemporalFrame *, void **));
ABI_FIELD(MFXSwitchProviderAPI, releaseState, 40, void (*)(void *));
ABI_FIELD(MFXSwitchProviderAPI, interpolation, 48, const MFXSwitchInterpolationAPI *);
ABI_FIELD(MFXSwitchProviderAPI, denoising, 56, const MFXSwitchDenoisingAPI *);

ABI_ASSERT(MFXSWITCH_UPSCALER_ABI == 1, "Review upscaler plugin ABI");
ABI_RECORD(MFXSwitchPluginContext, 32, resourceDirectory, context, weight);
ABI_FIELD(MFXSwitchPluginContext, resourceDirectory, 8, const char *);
ABI_FIELD(MFXSwitchPluginContext, context, 16, void *);
ABI_FIELD(MFXSwitchPluginContext, weight, 24, const void *(*)(void *, const char *, size_t *));

ABI_RECORD(MFXSwitchUpscalerAPI, 40, abiVersion, pluginID, modelID, encode, releaseState);
ABI_FIELD(MFXSwitchUpscalerAPI, abiVersion, 4, uint32_t);
ABI_FIELD(MFXSwitchUpscalerAPI, pluginID, 8, const char *);
ABI_FIELD(MFXSwitchUpscalerAPI, modelID, 16, const char *);
ABI_FIELD(MFXSwitchUpscalerAPI, encode, 24, bool (*)(const MFXSwitchTemporalFrame *, void **));
ABI_FIELD(MFXSwitchUpscalerAPI, releaseState, 32, void (*)(void *));

#undef ABI_RECORD
#undef ABI_FIELD
#undef ABI_MEMBERS
#undef ABI_SAME
#undef ABI_ASSERT
