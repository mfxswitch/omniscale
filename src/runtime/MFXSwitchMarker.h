// SPDX-License-Identifier: MIT
#pragma once
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// Look for the static SDK before any game initializer runs. Xcode can
// put the executable target's code in a separate debug image.
static inline bool MFXSwitchHasStaticRuntime(void) {
    const uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; ++i) {
        const struct mach_header *image = _dyld_get_image_header(i);
        if (!image) continue;
        unsigned long size = 0;
        const uint32_t *marker = (const uint32_t *)getsectiondata(
            (const struct mach_header_64 *)image, "__TEXT", "__mfxhost", &size);
        if (marker && size == sizeof(*marker) && *marker) return true;
    }
    return false;
}

// Check activation during election so an inactive copy never claims the
// hooks, even when a different image runs its constructor first.
static inline const uint32_t *MFXSwitchFirstInjectedRuntime(void) {
    const char *enabled = getenv("MFXSWITCH_ENABLED");
    if (enabled && !strcmp(enabled, "0")) return NULL;
    const bool optedIn = enabled && !strcmp(enabled, "1");
    const uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; ++i) {
        const struct mach_header *image = _dyld_get_image_header(i);
        if (!image || image->filetype != MH_DYLIB) continue;
        unsigned long size = 0;
        const uint32_t *marker = (const uint32_t *)getsectiondata(
            (const struct mach_header_64 *)image, "__TEXT", "__mfxinject", &size);
        if (!marker || size != sizeof(*marker) || !*marker) continue;
        if (!optedIn) {
            const char *path = _dyld_get_image_name(i);
            if (!path) continue;
            const char *slash = strrchr(path, '/');
            const char *name = slash ? slash + 1 : path;
            if (!strcmp(name, "libMFXSwitchRuntimeOptIn.dylib") ||
                !strcmp(name, "libMFXSwitchHostOptIn.dylib")) continue;
        }
        return marker;
    }
    return NULL;
}

static inline bool MFXSwitchHasRuntime(void) {
    return MFXSwitchHasStaticRuntime() || MFXSwitchFirstInjectedRuntime() != NULL;
}
