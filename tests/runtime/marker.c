// SPDX-License-Identifier: MIT
#include "MFXSwitchMarker.h"
#include <stdlib.h>

__attribute__((constructor)) static void probe(void) {
    setenv("MFX_TEST_PROBE", MFXSwitchHasStaticRuntime() ? "runtime" : "absent", 1);
}
