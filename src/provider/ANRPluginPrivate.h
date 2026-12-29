// SPDX-License-Identifier: MIT
// OmniScale internal. Not part of the frame generator plugin ABI and never
// installed in an SDK. OmniScale builds both sides and may change it freely.
#pragma once
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchFrameGenerator.h"
#include <stddef.h>

#define OMNISCALE_ANR_VERSION 1u
// OmniScale passes MFXSwitchInterpolationFrame through unchanged to its own
// build, which reads extraPresentation from the first reserved byte.
#ifdef __cplusplus
static_assert(sizeof(MFXSwitchFrameGeneratorFrame) == sizeof(MFXSwitchInterpolationFrame) &&
              offsetof(MFXSwitchFrameGeneratorFrame, commandBuffer) == offsetof(MFXSwitchInterpolationFrame, commandBuffer) &&
              offsetof(MFXSwitchFrameGeneratorFrame, reset) == offsetof(MFXSwitchInterpolationFrame, reset) &&
              offsetof(MFXSwitchFrameGeneratorFrame, reserved) == offsetof(MFXSwitchInterpolationFrame, extraPresentation));
#endif
#define OMNISCALE_ANR_LINK "anr" // FrameGenerators/anr names the assembled build.

// Select 1 (off), 2 or 3 displayed frames per rendered frame. Returns NULL for
// another version, when the provider uses the public 2x entry point instead.
// The record stays valid until exit. Its multiplier reports what the last
// accepted frame produced, and presentation hands over the extra 3x frame.
// Encode through the public table, whose state is shared by both modes.
#ifdef __cplusplus
extern "C"
#endif
__attribute__((visibility("default")))
const MFXSwitchInterpolationAPI *omniscale_anr_select(uint32_t version, uint32_t multiplier);
typedef const MFXSwitchInterpolationAPI *(*OmniScaleANRSelect)(uint32_t, uint32_t);
