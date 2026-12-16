// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "MFXSwitchMarker.h"
#include "RuntimeInternal.h"

__attribute__((used, section("__TEXT,__mfxprovider")))
static const uint32_t providerMarker = MFXSWITCH_PROVIDER_ABI;

// A game or bundled launcher will call the normal ABI entry point itself.
// A standalone provider must use its own assets, even if the default changes.
__attribute__((constructor)) void MFXSwitchStartStandaloneProvider() {
    if (MFXSwitchHasStaticRuntime() || MFXSwitchHasInjectedOwner() ||
        MFXSwitchFirstProvider() != &providerMarker) return;
    @autoreleasepool {
        Dl_info image{};
        if (!dladdr(&providerMarker, &image) || !image.dli_fname) return;
        NSString *library = [NSFileManager.defaultManager
            stringWithFileSystemRepresentation:image.dli_fname length:strlen(image.dli_fname)];
        NSString *parent = library.stringByResolvingSymlinksInPath.stringByDeletingLastPathComponent;
        NSString *directory = parent.stringByDeletingLastPathComponent;
        if ([parent.lastPathComponent isEqualToString:@"Frameworks"])
            directory = [directory stringByAppendingPathComponent:@"Resources/MFXSwitch"];
        if (!directory.isAbsolutePath) return;

        // Installed MetalFX methods outlive the caller's dlopen handle.
        void *pin = dlopen(image.dli_fname, RTLD_LOCAL | RTLD_NOW | RTLD_NOLOAD);
        if (!pin) return;
        if (!mfxruntime::startStandalone(directory.fileSystemRepresentation)) dlclose(pin);
    }
}
