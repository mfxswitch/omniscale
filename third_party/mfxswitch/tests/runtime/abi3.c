// SPDX-License-Identifier: MIT
#include "abi3.h"
#include <assert.h>
#include <stddef.h>
#include <string.h>

#ifdef BUILD_PROVIDER
// A short record and a longer record, with no shared array stride.
static const Model3 first = {sizeof(Model3), "short", "Short"};
static const struct {
    Model3 prefix;
    const char *derivedFrom;
    uint64_t future;
} second = {{sizeof(second), "long", "Long"}, "mfx.amd.fsr.4.1.1", 123};

// An incomplete pointer is absent, even if its first byte is nonzero.
static const struct {
    Model3 prefix;
    unsigned char partial;
} third = {{sizeof(Model3) + 1, "partial", "Partial"}, 0xff};

static const Model3 *model(uint32_t i) {
    return i == 0 ? &first : i == 1 ? &second.prefix : i == 2 ? &third.prefix : NULL;
}
static uint32_t current(void) { return 0; }
static bool encode(uint32_t i, const Frame3 *frame, void **state) {
    assert(frame->structSize >= sizeof(Frame3));
    assert(frame->descriptor && frame->scaler && frame->commandBuffer && !frame->metal4);
    return i == 0 && frame->reset;
}
static void release(void *state) {}
const Provider3 *mfxswitch_get_provider(uint32_t abi, const char *directory) {
    static const Provider3 api = {sizeof(api), 3, model, 3, current, encode, release};
    return abi == 3 ? &api : NULL;
}
#else
// An ABI 3 reader must still see the current template's required fields.
#include <dlfcn.h>
int main(int argc, char **argv) {
    assert(argc == 3);
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    assert(lib);
    const Provider3 *(*entry)(uint32_t, const char *) = dlsym(lib, "mfxswitch_get_provider");
    assert(entry && !entry(2, argv[2]));
    const Provider3 *api = entry(3, argv[2]);
    assert(api && api->structSize >= sizeof(*api) && api->abiVersion == 3);
    assert(api->modelCount == 1 && api->defaultModel() == 0 && api->encode && api->releaseState);
    const Model3 *m = api->getModel(0);
    assert(m && m->structSize >= sizeof(*m) && !strcmp(m->identifier, "com.example.bilinear.scale"));
    assert(m->name && !api->getModel(1));
    // Send only the frozen frame prefix. The template declines Metal 4.
    Frame3 frame = {.structSize = sizeof(Frame3), .metal4 = true, .reset = true};
    void *state = NULL;
    assert(api->defaultModel() == 0 && !api->encode(0, &frame, &state) && !state);
}
#endif
