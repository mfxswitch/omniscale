// SPDX-License-Identifier: MIT
#include "../../src/provider/PluginCatalog.h"
#include <cstdlib>

// A standalone provider discovers plugins while dlopen holds the loader lock.
__attribute__((constructor)) static void inspectDuringStartup() {
    @autoreleasepool {
        if (!fsr4_plugins::inspect(@(getenv("TEST_PLUGIN_PATH"))).ready()) abort();
    }
}
