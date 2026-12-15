import Foundation
import CryptoKit

struct NotProtonGame: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let installation: URL
    var dlssDetected = false
    var builtInMFXSwitch = false
    func ready(supported: Bool, state: NotProtonPlugin.State) -> Bool {
        builtInMFXSwitch ? state == .absent || state == .installed : supported && state == .installed
    }

    var launchURL: URL? {
        guard let number = UInt32(id), number > 0 else { return nil }
        return URL(string: "steam://rungameid/\(number)")
    }
}

/// One shared descriptor across providers. The private runtime is migration-only.
/// Steam owns activation of the switch for each AppID.
struct NotProtonPlugin: Sendable {
    let home: URL
    private static let runtimePath = "Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib"
    private static let copiedPaths = ["Library/Application Support/notproton/libMFXSwitchRuntime.dylib",
                                      "Library/Application Support/notproton/libMFXSwitchHost.dylib"]
    private let relative = ".local/share/fsr4-mac/notproton"
    private var fm: FileManager { .default }
    var root: URL { home.appendingPathComponent(relative) }
    private var plugins: URL { home.appendingPathComponent("Library/Application Support/notproton/plugins") }
    var config: URL { plugins.appendingPathComponent("60-mfxswitch.conf") }
    var legacyConfig: URL { plugins.appendingPathComponent("60-fsr4-mac.conf") }
    private var marker: URL { root.appendingPathComponent(".fsr4-managed") }
    private var owned: Bool {
        (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false &&
        (try? String(contentsOf: marker, encoding: .utf8)) == "org.fsr4mac.notproton.v1"
    }

    private static let prefix = "# MFXSwitch NotProton plugin v"
    private static let version = 5
    private static func header(group: String) -> String {
        """
        [NOTPROTON_MFXSWITCH_DEFAULT]
        name = MFXSwitch
        label = Use default provider
        description = Load the default MFXSwitch provider for MetalFX.
        group = \(group)
        inject = 1
        """
    }

    // Released v1 and v2 loaded the provider directly. Match only exact templates.
    private static func directProvider(_ version: Int, group: String) -> Data {
        Data("""
        \(prefix)\(version)
        \(header(group: group))
        requires = Library/Application Support/MFXSwitch/default/lib/libMFXSwitch.dylib
        requires = /Library/Application Support/MFXSwitch/default/lib/libMFXSwitch.dylib
        env = MFXSWITCH_NOTPROTON=1

        """.utf8)
    }
    private static let directDescriptors = [
        directProvider(1, group: "MFXSwitch"),
        directProvider(2, group: "MFXSwitch (FSR4)")
    ]

    private static func configuration(version: Int = Self.version) -> Data {
        Data("""
        \(prefix)\(version)
        \(header(group: "MFXSwitch (FSR4)"))
        requires = \(runtimePath)
        env = MFXSWITCH_NOTPROTON=1

        """.utf8)
    }

    // Preview descriptors identified their own runtime copy by digest.
    private static func copiedConfiguration(_ digest: String, version: Int, path: String) -> Data {
        Data("""
        \(prefix)\(version)
        # SHA256 \(digest)
        \(header(group: version == 2 ? "MFXSwitch" : "MFXSwitch (FSR4)"))
        requires = \(path)
        env = MFXSWITCH_NOTPROTON=1

        """.utf8)
    }

    private func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    // Freeze the old templates so migration works even without the old runtime.
    private func oldConfiguration(mode: NativeMode? = nil, grouped: Bool = false) -> Data {
        var settings = ["FSR4_ROOT": "~/\(relative)", "FSR4_REPLACE": "1", "FSR4_COMPILE": "0",
                        "FSR4_PANEL": "0", "FSR4_RCAS": "0", "FSR4_SETTINGS": "none"]
        if let mode {
            settings["FSR4_PROFILE"] = mode.profile
            if mode.profile != nil { settings["FSR4_VERSION"] = mode.version }
        } else {
            settings["FSR4_GLOBAL_MODE"] = "1"
        }
        let lines = settings.keys.sorted().map { "env = \($0)=\(settings[$0]!)" }
        let header = """
        [NOTPROTON_FSR4_MAC]
        name = FSR 4 for Mac
        label = FSR 4
        description = Replace MetalFX Temporal with \(mode.map { "FSR 4 " + $0.rawValue } ?? "the mode selected in FSR4Mac"). Enable DLSS in supported games.
        inject = 1
        requires = \(relative)/libfsr4hook.dylib
        """
        let group = grouped ? ["group = FSR4Mac"] : []
        return Data(([header] + group + lines + [""]).joined(separator: "\n").utf8)
    }

    enum State: Equatable { case absent, installed, repair, conflict }
    // Treat dangling links and unreadable entries as occupied.
    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT
    }

    var needsLegacyRemoval: Bool { legacyState == .repair }

    private var legacyState: State {
        let hasRoot = exists(root)
        if hasRoot && !owned { return .conflict }
        guard exists(legacyConfig) else { return hasRoot ? .repair : .absent }
        guard let bytes = regularFile(legacyConfig) else { return .conflict }
        for grouped in [true, false] {
            let current = oldConfiguration(grouped: grouped)
            let previous = String(decoding: current, as: UTF8.self)
                .replacingOccurrences(of: "the mode selected in FSR4Mac", with: "the selected launcher mode")
            if bytes == current || bytes == Data(previous.utf8) { return .repair }
        }
        // Recognize older managed files for explicit update or removal.
        for mode in [NativeMode.full, .lite] {
            if bytes == oldConfiguration(mode: mode) {
                return .repair
            }
        }
        return .conflict
    }

    private func regularFile(_ url: URL) -> Data? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? Data(contentsOf: url)
    }

    private func version(of data: Data) -> Int? {
        let header = String(decoding: data.prefix(64), as: UTF8.self).prefix { $0 != "\n" }
        guard header.hasPrefix(Self.prefix) else { return nil }
        return Int(header.dropFirst(Self.prefix.count))
    }

    private func usesRegistry(_ data: Data) -> Bool {
        guard let version = version(of: data), version >= Self.version else { return false }
        return data == Self.configuration(version: version)
    }

    private func verifiedCopy(_ data: Data) -> URL? {
        guard let version = version(of: data), (2...4).contains(version) else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", maxSplits: 2)
        guard lines.count == 3 else { return nil }
        let hash = String(lines[1].dropFirst("# SHA256 ".count))
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit),
              let path = Self.copiedPaths.first(where: {
                  data == Self.copiedConfiguration(hash, version: version, path: $0)
              }) else { return nil }
        let file = home.appendingPathComponent(path)
        return !exists(file) || regularFile(file).map(digest) == hash ? file : nil
    }

    var state: State {
        let legacy = legacyState
        guard legacy != .conflict else { return .conflict }
        guard exists(config) else { return legacy }
        guard let data = regularFile(config) else { return .conflict }
        if Self.directDescriptors.contains(data) || verifiedCopy(data) != nil { return .repair }
        guard usesRegistry(data) else { return .conflict }
        return legacy == .repair ? .repair : .installed
    }

    var conflictLocation: URL {
        if exists(root) && !owned { return root }
        if legacyState == .conflict { return legacyConfig }
        return config
    }

    // Capture the files shown at confirmation. Never move an unmanaged runtime,
    // symlink, directory or unreadable file into a backup.
    var replacement: [URL: Data]? {
        guard !exists(root) || owned else { return nil }
        var files = [URL: Data]()
        if exists(config) {
            guard let data = regularFile(config) else { return nil }
            if !usesRegistry(data) && verifiedCopy(data) == nil && !Self.directDescriptors.contains(data) {
                files[config] = data
            }
        }
        if legacyState == .conflict {
            guard let data = regularFile(legacyConfig) else { return nil }
            files[legacyConfig] = data
        }
        return files.isEmpty ? nil : files
    }

    @discardableResult
    func replace(_ approved: [URL: Data]) throws -> [URL] {
        guard replacement == approved else { throw CocoaError(.fileWriteFileExists) }
        var backups = [URL: URL]()
        do {
            for file in approved.keys {
                let backup = file.appendingPathExtension(UUID().uuidString + ".bak")
                try fm.moveItem(at: file, to: backup)
                backups[file] = backup
            }
            try install()
            return Array(backups.values)
        } catch {
            for (file, backup) in backups where !exists(file) {
                try fm.moveItem(at: backup, to: file)
            }
            throw error
        }
    }

    func install() throws {
        guard state != .conflict else { throw CocoaError(.fileWriteFileExists) }
        if let data = regularFile(config) {
            if !usesRegistry(data) {
                if let copy = verifiedCopy(data) {
                    if exists(copy) { try fm.removeItem(at: copy) }
                } else if !Self.directDescriptors.contains(data) {
                    throw CocoaError(.fileWriteFileExists)
                }
                try Self.configuration().write(to: config, options: .atomic)
            }
        } else {
            try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
            try Self.configuration().write(to: config, options: .withoutOverwriting)
        }
        try removeLegacy()
    }

    func removeLegacy() throws {
        guard legacyState != .conflict else { throw CocoaError(.fileWriteFileExists) }
        if exists(legacyConfig) { try fm.removeItem(at: legacyConfig) }
        if owned { try fm.removeItem(at: root) }
    }

    func remove() throws {
        guard state != .conflict else { throw CocoaError(.fileWriteFileExists) }
        try removeLegacy()
        if let data = regularFile(config), let copy = verifiedCopy(data), exists(copy) {
            try fm.removeItem(at: copy)
        }
        if exists(config) { try fm.removeItem(at: config) }
    }

    static func supportsPlugins(_ version: String) -> Bool {
        version.compare("1.3.0", options: .numeric) != .orderedAscending
    }
}
