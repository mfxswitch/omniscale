// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#if defined(SWIFTPM_MODULE_BUNDLE)
NSString *MFXSwitchPackageResources(void) {
    return SWIFTPM_MODULE_BUNDLE.resourcePath;
}
#endif
