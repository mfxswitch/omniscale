#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <mach-o/dyld.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: dlopen_test <binary>\n");
        return 2;
    }
    // An install probe must never initialize the user's provider.
    int checkRuntime = argc > 2 && !strcmp(argv[2], "--require-runtime");
    if (checkRuntime) unsetenv("MFXSWITCH_ENABLED");
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }
    if (checkRuntime) {
        for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
            const char *path = _dyld_get_image_name(i);
            const char *name = path ? strrchr(path, '/') : NULL;
            if (name && !strcmp(name + 1, "libMFXSwitchRuntimeOptIn.dylib")) {
                puts("MFXSwitch opt-in runtime loaded");
                return 0;
            }
        }
        fprintf(stderr, "MFXSwitch opt-in runtime missing\n");
        return 1;
    }
    printf("dlopen ok\n");
    return 0;
}
