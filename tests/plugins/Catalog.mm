// SPDX-License-Identifier: MIT
// The real provider table with the renderer and manager monitor stubbed out.
// No Metal device or installed app is required.
#include "../../src/provider/FSR4Plugins.h"
#include <cassert>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>

static int mode = 4;
extern "C" void fsr4_provider_start() {}
extern "C" int fsr4_provider_mode() { return mode; }
extern "C" int fsr4_plugin_mode(const char *);
extern "C" void fsr4_provider_release(void *) {}
extern "C" bool fsr4_provider_encode(int, const MFXSwitchTemporalFrame *, void **) { return false; }
extern "C" bool fsr4_plugin_encode(const MFXSwitchUpscalerAPI *api, int, const MFXSwitchTemporalFrame *frame, void **state) {
    bool ok = api->encode(frame, state);
    if (*state) api->releaseState(*state);
    *state = nullptr;
    return ok;
}
const MFXSwitchInterpolationAPI *fsr4_provider_interpolation(const char *) { return nullptr; }

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2 || argc == 3);
        auto p = mfxswitch_get_provider(MFXSWITCH_PROVIDER_ABI, argv[1]);
        assert(p && !p->getModel(p->modelCount));
        if (argc == 3) {
            assert(p->modelCount == 1);
            mode = 0;
            assert(p->defaultModel() == (!strcmp(argv[2], "experimental") ? MFXSWITCH_MANAGED_MODEL : 0));
            mode = 5;
            assert(p->defaultModel() == 0);
            return 0;
        }
        assert(p->defaultModel() == MFXSWITCH_MANAGED_MODEL);
        assert(!dlsym(RTLD_DEFAULT, "mfxswitch_get_upscaler"));
        mode = fsr4_plugin_mode("missing");
        assert(mode < 0 && p->defaultModel() == MFXSWITCH_MANAGED_MODEL);
        for (int pass = 0; pass < 2; ++pass) {
            for (uint32_t i = 0; i < p->modelCount; ++i) {
                auto model = p->getModel(i);
                mode = fsr4_plugin_mode(model->identifier);
                assert(p->defaultModel() == i);
                MFXSwitchTemporalFrame f{sizeof(f), &mode, &mode, &mode, false, true, nullptr, nullptr};
                void *state = nullptr;
                assert(p->encode(i, &f, &state));
                printf("%s=%s ", model->identifier, model->name);
            }
            puts("done");
            fflush(stdout);
            if (pass == 1 || getchar() == EOF) break;
            assert(mfxswitch_get_provider(MFXSWITCH_PROVIDER_ABI, argv[1]) == p);
        }
    }
}
