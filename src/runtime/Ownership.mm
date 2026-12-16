// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#include "RuntimeInternal.h"

// The class and interned selector have the same identity in every image.
// Only bundled runtimes and providers reserve the MetalFX hooks.
static const void *ownershipKey() {
    return sel_registerName("mfxswitch_process_runtime_owner");
}

bool mfxruntime::checkRuntimeOwnership(bool claim) {
    Class cls = MTLFXTemporalScalerDescriptor.class;
    @synchronized (cls) {
        if (objc_getAssociatedObject(cls, ownershipKey())) {
            NSLog(@"MFXSwitch: another runtime already initialized. This copy will stay inactive.");
            return false;
        }
        if (claim) objc_setAssociatedObject(cls, ownershipKey(), cls, OBJC_ASSOCIATION_ASSIGN);
        return true;
    }
}
