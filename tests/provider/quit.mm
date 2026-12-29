// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include <cassert>
#include <cstdlib>
#include <dlfcn.h>
#include <unistd.h>

// Stand in for a game's own slow static destructors, which run after ours.
struct Slow { ~Slow() { usleep(120000); } };

int main(int argc, char **argv) {
    static Slow slow;
    assert(argc == 4);
    auto handle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    auto entry = (MFXSwitchProviderEntry)dlsym(handle, "mfxswitch_get_provider");
    assert(entry);
    auto provider = entry(MFXSWITCH_PROVIDER_ABI, [@(argv[2]) stringByResolvingSymlinksInPath].fileSystemRepresentation);
    assert(provider && provider->interpolation->multiplier() == 2);
    usleep(atoi(argv[3]) * 1000);
}
