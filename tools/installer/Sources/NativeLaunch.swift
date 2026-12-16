import Foundation

enum NativeMode: RawRepresentable, Hashable, Sendable, CaseIterable {
    case full, fullRG, lite, liteRG, system, v3, v4, bbr
    case plugin(String)

    // Only built-ins are enumerable without a particular provider's snapshot.
    static let allCases: [NativeMode] = [.full, .fullRG, .lite, .liteRG, .system, .v3, .v4, .bbr]

    var rawValue: String {
        switch self {
        case .full: "full"
        case .fullRG: "fullRG"
        case .lite: "lite"
        case .liteRG: "liteRG"
        case .system: "system"
        case .v3: "V3"
        case .v4: "V4"
        case .bbr: "BBR"
        case .plugin(let model): "plugin:" + model
        }
    }

    init?(rawValue: String) {
        if let mode = Self.allCases.first(where: { $0.rawValue == rawValue }) {
            self = mode
            return
        }
        guard rawValue.hasPrefix("plugin:") else { return nil }
        let id = String(rawValue.dropFirst(7))
        guard id.utf8.count <= 255, id != "system",
              id.wholeMatch(of: /[A-Za-z0-9_-]+(?:[.][A-Za-z0-9_-]+)*/) != nil else { return nil }
        self = Self.model(id)
    }

    static func model(_ id: String) -> NativeMode {
        switch id {
        case "mfx.amd.fsr.4.1.1": .full
        case "mfx.amd.fsr.4.1.2": .lite
        case "fsr.4.1.1.rg": .fullRG
        case "fsr.4.1.2.rg": .liteRG
        default: .plugin(id)
        }
    }

    var name: String {
        switch self {
        case .full: "FSR 4 Full"
        case .fullRG: "FSR 4 Full RG"
        case .lite: "FSR 4 Lite"
        case .liteRG: "FSR 4 Lite RG"
        case .system: "MetalFX"
        case .v3, .v4, .bbr: "MetalFX " + rawValue
        case .plugin(let id): id
        }
    }

    // Apple M5, 1280x720 → 1920x1080, patterned motion. See NATIVE_RUNTIME.md.
    var milliseconds: Double? {
        switch self {
        case .full: 2.724
        case .fullRG: 2.060
        case .lite: 1.702
        case .liteRG: 1.842
        case .v3: 0.659
        case .v4: 0.663
        case .bbr: 2.712
        case .system, .plugin: nil
        }
    }

    enum Tier: Sendable { case low, medium, high }

    // Group the three clusters of reference timings. Quality is a qualitative guide.
    var performance: Tier? {
        guard let milliseconds else { return nil }
        if milliseconds < 1 { return .high }
        if milliseconds < 2.5 { return .medium }
        return .low
    }

    var quality: Tier? {
        switch self {
        case .v3, .v4: .low
        case .bbr, .lite, .liteRG, .fullRG: .medium
        case .full: .high
        case .system, .plugin: nil
        }
    }

    static func file(in support: URL) -> URL {
        support.appendingPathComponent("fsr4-native-macos/override-mode")
    }

    static func saved(in support: URL = .applicationSupportDirectory) -> NativeMode {
        guard let value = try? String(contentsOf: file(in: support), encoding: .utf8) else { return .lite }
        return NativeMode(rawValue: value) ?? .lite
    }

    var profile: String? {
        switch self {
        case .full: "exact-fast"
        case .lite: "int8-lite"
        case .fullRG: "lossy2"
        case .liteRG: "int8-lite-lossy"
        default: nil
        }
    }
    var version: String { self == .lite || self == .liteRG ? "4.1.2" : "4.1.1" }
}

// Both launch paths use the same per-process settings. Keep the client's
// existing libraries (notably the Steam overlay) and game-specific variables.
struct NativeLaunch: Sendable {
    let contents: URL
    var runtime: URL { contents.appendingPathComponent("Frameworks/libMFXSwitchRuntime.dylib") }
    var helper: URL { contents.appendingPathComponent("Helpers/FSR4Steam") }
    private var resolvedRuntime: String? {
        let file = runtime.resolvingSymlinksInPath()
        let frameworks = contents.resolvingSymlinksInPath().appendingPathComponent("Frameworks")
        guard file.path.hasPrefix(frameworks.path + "/"), !file.path.contains(":"),
              FileManager.default.isReadableFile(atPath: file.path),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file.path
    }
    var ready: Bool { resolvedRuntime != nil }
    var steamOptions: String { "\"\(helper.path)\" global %command%" }

    func environment(_ inherited: [String: String], steamID: String? = nil) -> [String: String] {
        var env = inherited.filter { !$0.key.hasPrefix("FSR4_") }
        if let steamID {
            env["SteamAppId"] = steamID
            env["SteamGameId"] = steamID
        }
        guard let path = resolvedRuntime else { return env }
        // Retire only our own old injection paths. A different launcher's
        // runtime can coexist and will defer to the first participating runtime.
        let ours: Set<String> = [path, runtime.path,
            contents.appendingPathComponent("Frameworks/libMFXSwitchHost.dylib").path,
            contents.appendingPathComponent("Frameworks/libMFXSwitch.dylib").path,
            contents.appendingPathComponent("Resources/NativeRuntime/libfsr4hook.dylib").path]
        let libraries = (env["DYLD_INSERT_LIBRARIES"] ?? "").split(separator: ":").map(String.init)
        env["DYLD_INSERT_LIBRARIES"] = ([path] + libraries.filter { !ours.contains($0) }).joined(separator: ":")
        return env
    }
}
