// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#include <cassert>
#include <cstring>
#include <cstdlib>
#include <dlfcn.h>
#include "MFXSwitchMarker.h"

#ifdef STATIC_GAME
#include "MFXSwitchRuntime.h"
#endif

static bool ownedBy(Class cls, SEL sel, const char *path) {
    Dl_info info{};
    auto imp = class_getMethodImplementation(cls, sel);
    assert(dladdr((void *)imp, &info));
    return [@(path).stringByResolvingSymlinksInPath isEqualToString:@(info.dli_fname).stringByResolvingSymlinksInPath];
}

static void checkOwner(const char *path, bool active) {
    assert(ownedBy(MTLFXTemporalScalerDescriptor.class, @selector(newTemporalScalerWithDevice:), path) == active);
    assert(ownedBy(MTLFXTemporalDenoisedScalerDescriptor.class, @selector(newTemporalDenoisedScalerWithDevice:), path) == active);
    assert(ownedBy(MTLFXTemporalDenoisedScalerDescriptor.class, @selector(newTemporalDenoisedScalerWithDevice:compiler:), path) == active);
    assert(ownedBy(MTLFXFrameInterpolatorDescriptor.class, @selector(newFrameInterpolatorWithDevice:), path) == active);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 3 || argc == 4);
        assert(!dlsym(RTLD_DEFAULT, "MFXSwitchInitialize"));
        const char *provider = getenv("MFX_TEST_PROVIDER");
        assert(provider);
#ifdef STATIC_GAME
        if (argc == 4) {
            assert(getenv("MFX_TEST_LOADED") && !getenv("MFX_TEST_ONCE"));
            checkOwner(provider, false);
            MFXSwitchInitialize();
            checkOwner(argv[0], false);
            checkOwner(provider, true);
            assert(getenv("MFX_TEST_ONCE") && !getenv("MFX_TEST_TWICE"));
            return 0;
        }
        // Neither injected copy should even open the provider before game init.
        assert(!getenv("MFX_TEST_LOADED"));
        checkOwner(argv[1], false);
        checkOwner(argv[2], false);
        MFXSwitchInitializeWithoutProvider();
        checkOwner(argv[0], false);
        assert(!getenv("MFX_TEST_LOADED"));
#else
        if (argc == 4 && !strncmp(argv[3], "engine-", 7)) {
            const bool startup = !strcmp(argv[3], "engine-startup");
            const bool injected = !strcmp(argv[3], "engine-late");
            assert(MFXSwitchHasStaticRuntime() == startup);
            assert(!!getenv("MFX_TEST_LOADED") == injected);
            checkOwner(provider, injected);
            void *engine = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
            assert(engine && MFXSwitchHasStaticRuntime());
            auto initialize = (bool (*)())dlsym(engine, "initializeGameRuntime");
            assert(initialize && initialize() == !injected);
            checkOwner(provider, injected || startup);
            checkOwner(argv[2], false);
            assert(!!getenv("MFX_TEST_ONCE") == (startup || injected));
            assert(!getenv("MFX_TEST_TWICE"));
            return 0;
        }
        if (argc == 4) {
            assert(!!getenv("MFX_TEST_LOADED") == !strcmp(argv[3], "disabled-provider"));
            assert(!getenv("MFX_TEST_ONCE"));
            assert(!MFXSwitchHasRuntime());
            checkOwner(provider, false);
            checkOwner(argv[1], false);
            checkOwner(argv[2], false);
            if (strcmp(argv[3], "late")) return 0;
            assert(dlopen(argv[1], RTLD_NOW | RTLD_LOCAL));
        }
        assert(MFXSwitchHasRuntime());
        checkOwner(provider, true);
        checkOwner(argv[1], false);
        checkOwner(argv[2], false);
        assert(getenv("MFX_TEST_ONCE"));
        assert(dlopen(argv[2], RTLD_NOW | RTLD_LOCAL));
        checkOwner(provider, true);
        checkOwner(argv[1], false);
        assert(!getenv("MFX_TEST_TWICE"));
#endif
    }
}
