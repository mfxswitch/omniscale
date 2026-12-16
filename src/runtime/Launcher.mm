// SPDX-License-Identifier: MIT
#include "MFXSwitchMarker.h"
#include "RuntimeInternal.h"

// This section is visible before any runtime constructor runs. Losing copies
// must not initialize the SDK, check preferences or open the provider.
#ifdef MFXSWITCH_BUNDLED_FSR4
constexpr uint32_t launcherKind = MFXSWITCH_PROVIDER_ABI;
#else
constexpr uint32_t launcherKind = MFXSWITCH_LOADER_MARKER;
#endif
__attribute__((used, section("__TEXT,__mfxinject")))
static const uint32_t launcherMarker = launcherKind;

__attribute__((constructor)) static void launchRuntime() {
    if (MFXSwitchHasStaticRuntime() || MFXSwitchFirstInjectedRuntime() != &launcherMarker) return;
    @autoreleasepool {
#ifdef MFXSWITCH_BUNDLED_FSR4
        MFXSwitchInitialize();
#else
        if (!MFXSwitchFirstProvider()) mfxruntime::loadDefaultProvider();
#endif
    }
}
