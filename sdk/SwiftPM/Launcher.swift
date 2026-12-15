// SPDX-License-Identifier: MIT
#if !os(macOS)
#error("MFXSwitchLauncher requires macOS")
#endif
import Foundation

public enum MFXSwitchLauncher {
    /// Pass this file URL to the game launcher. A missing bundle entry yields nil.
    public static var runtimeURL: URL? {
        Bundle.module.url(forResource: "libMFXSwitchRuntime", withExtension: "dylib",
                          subdirectory: "Launcher/lib")
    }
}
