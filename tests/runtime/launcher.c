// SPDX-License-Identifier: MIT
// Listing providers alone must not mark a launcher as a MetalFX runtime.
#include "MFXSwitchRuntime.h"
#include <assert.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    assert(getenv("MFX_TEST_PROBE") && !strcmp(getenv("MFX_TEST_PROBE"), "absent"));
    MFXSwitchProviderList *list = MFXSwitchListProviders();
    assert(MFXSwitchGetProviderCount(list) >= 2 && !getenv("MFX_TEST_LOADED"));
    MFXSwitchReleaseProviderList(list);
}
