// SPDX-License-Identifier: MIT
#if !os(macOS)
#error("MFXSwitchLauncher requires macOS")
#endif
import Foundation

public enum MFXSwitchLauncher {
    public struct BundledModel: Identifiable, Hashable, Sendable {
        /// Exact value for MFXSWITCH_BUNDLED_DEFAULT.
        public let id: String
        public let name: String
    }

    /// Package metadata only. Reading this list never loads the runtime or a provider.
    public static let bundledModels: [BundledModel] = [
        // @BUNDLED_MODELS@
    ]

    /// Pass this file URL to the game launcher. A missing bundle entry yields nil.
    public static var runtimeURL: URL? {
        Bundle.module.url(forResource: "libMFXSwitchRuntime", withExtension: "dylib",
                          subdirectory: "Launcher/lib")
    }
}
