// SPDX-License-Identifier: MIT
#pragma once
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// Safe to call in an injected runtime before the game initializes its static SDK.
// Inserted dylibs can precede the main executable in dyld's image list.
static inline bool MFXSwitchHasStaticRuntime(void) {
    const struct mach_header_64 *main = NULL;
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const struct mach_header *header = _dyld_get_image_header(i);
        if (header && header->filetype == MH_EXECUTE) {
            main = (const struct mach_header_64 *)header;
            break;
        }
    }
    if (!main) return false;
    unsigned long length = 0;
    const uint32_t *marker = (const uint32_t *)getsectiondata(main, "__TEXT", "__mfxhost", &length);
    return marker && length == sizeof(*marker) && *marker != 0;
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
