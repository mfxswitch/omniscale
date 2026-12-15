import Foundation

struct BundledPayload: Sendable {
    let version: String
    let tools: URL
}

enum Payload {
    /// Set FSR4_INSTALLER_ROOT to use another folder (used by tests).
    static var installRoot: URL {
        if let custom = ProcessInfo.processInfo.environment["FSR4_INSTALLER_ROOT"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/fsr4-native-macos")
    }

    static func bundled(in bundle: Bundle = .main) -> BundledPayload? {
        guard let tools = bundle.resourceURL?.appendingPathComponent("CrossOver"),
              FileManager.default.fileExists(atPath: tools.appendingPathComponent("dlopen_test").path),
              FileManager.default.isReadableFile(atPath: bundle.bundleURL.appendingPathComponent("Contents/Frameworks/libMFXSwitchRuntime.dylib").path),
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
        let release = bundle.object(forInfoDictionaryKey: "FSR4ReleaseVersion") as? String ?? version
        return BundledPayload(version: "v" + release, tools: tools)
    }
}
