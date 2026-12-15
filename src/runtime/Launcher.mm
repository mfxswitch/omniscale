// SPDX-License-Identifier: MIT
#include "MFXSwitchMarker.h"
#include "MFXSwitchProvider.h"

// This section is visible before any runtime constructor runs. Losing copies
// must not initialize the SDK, check preferences or open the provider.
__attribute__((used, section("__TEXT,__mfxinject")))
static const uint32_t launcherMarker = MFXSWITCH_PROVIDER_ABI;

__attribute__((constructor)) static void launchRuntime() {
    if (MFXSwitchHasStaticRuntime() || MFXSwitchFirstInjectedRuntime() != &launcherMarker) return;
    @autoreleasepool {
        MFXSwitchInitialize();
    }
}
