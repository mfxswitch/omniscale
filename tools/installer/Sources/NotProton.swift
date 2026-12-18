import Foundation
import CryptoKit

struct NotProtonGame: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let installation: URL
    var dlssDetected = false
    var isShortcut = false

    func ready(supported: Bool, state: NotProtonPlugin.State) -> Bool {
        supported && state == .installed
    }

    var launchURL: URL? {
        guard let number = UInt32(id), number > 0 else { return nil }
        // Steam uses the 32-bit AppID for tool mappings and a 64-bit game ID to launch shortcuts.
        let gameID = isShortcut ? (UInt64(number) << 32) | 0x0200_0000 : UInt64(number)
        return URL(string: "steam://rungameid/\(gameID)")
    }
}

/// Keep the launcher available to Steam even when no provider is registered.
/// Steam owns activation of the switch for each AppID.
struct NotProtonPlugin: Sendable {
    let home: URL
    let source: URL
    private static let runtimePath = "Library/Application Support/notproton/libMFXSwitchRuntime.dylib"
    private static let previousPath = "Library/Application Support/notproton/libMFXSwitchHost.dylib"
    private var previousRuntime: URL { home.appendingPathComponent(Self.previousPath) }
    var runtime: URL { home.appendingPathComponent(Self.runtimePath) }
    private let relative = ".local/share/fsr4-mac/notproton"
    private var fm: FileManager { .default }
    var root: URL { home.appendingPathComponent(relative) }
    private var plugins: URL { home.appendingPathComponent("Library/Application Support/notproton/plugins") }
    var config: URL { plugins.appendingPathComponent("60-mfxswitch.conf") }
    var legacyConfig: URL { plugins.appendingPathComponent("60-fsr4-mac.conf") }
    private var marker: URL { root.appendingPathComponent(".fsr4-managed") }
    private var owned: Bool {
        (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false &&
        regularFile(marker) == Data("org.fsr4mac.notproton.v1".utf8)
    }

    private static let prefix = "# MFXSwitch NotProton plugin v"
    private static let version = 8
    private static let displayName = "OmniScale MFXSwitch Plugin"
    private static func header(group: String, name: String = "MFXSwitch") -> String {
        """
        [NOTPROTON_MFXSWITCH_DEFAULT]
        name = \(name)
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
    private static let descriptorOnly = [
        directProvider(1, group: "MFXSwitch"),
        directProvider(2, group: "MFXSwitch (FSR4)"),
        // v5 made Steam availability depend on the current default registration.
        Data("""
        \(prefix)5
        \(header(group: "MFXSwitch (FSR4)"))
        requires = Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib
        env = MFXSWITCH_NOTPROTON=1

        """.utf8)
    ]

    // Bind the shared descriptor to its own copy of the launcher. Moving or
    // replacing a manager must not break games or claim an unrelated dylib.
    private static func configuration(_ digest: String, version: Int = Self.version, path: String = Self.runtimePath) -> Data {
        let legacyGroup = version == 2 ? "MFXSwitch" : "MFXSwitch (FSR4)"
        let descriptor = version < 8 ? header(group: legacyGroup) : header(group: displayName, name: displayName)
        return Data("""
        \(prefix)\(version)
        # SHA256 \(digest)
        \(descriptor)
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

    private func compatible(_ data: Data, previous: Bool = false) -> Bool {
        let path = previous ? Self.previousPath : Self.runtimePath
        let file = home.appendingPathComponent(path)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", maxSplits: 2)
        guard lines.count == 3, lines[0].hasPrefix(Self.prefix),
              let version = Int(lines[0].dropFirst(Self.prefix.count)), version >= 2, version != 5 else { return false }
        let hash = String(lines[1].dropFirst("# SHA256 ".count))
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit),
              data == Self.configuration(hash, version: version, path: path) else { return false }
        return !exists(file) || regularFile(file).map(digest) == hash
    }

    // Refresh verified older copies without downgrading newer plugins.
    private func needsRuntimeUpdate(_ data: Data) -> Bool {
        (2..<Self.version).contains { data.starts(with: "\(Self.prefix)\($0)\n".utf8) }
    }

    private var sharedState: State {
        guard exists(config) else { return exists(runtime) ? .conflict : .absent }
        guard let data = regularFile(config) else { return .conflict }
        if Self.descriptorOnly.contains(data) || compatible(data, previous: true) { return exists(runtime) ? .conflict : .repair }
        guard compatible(data) else { return .conflict }
        if needsRuntimeUpdate(data) { return .repair }
        return exists(runtime) ? .installed : .repair
    }

    var state: State {
        let legacy = legacyState
        guard legacy != .conflict else { return .conflict }
        let shared = sharedState
        return legacy == .repair && shared != .conflict ? .repair : shared
    }

    // Only retire the private plugin once its replacement is installed.
    var canRetireLegacy: Bool { needsLegacyRemoval && sharedState == .installed }

    var conflictLocation: URL {
        if exists(root) && !owned { return root }
        if legacyState == .conflict { return legacyConfig }
        return exists(runtime) ? runtime : config
    }

    // Capture the files shown at confirmation. Never move an unmanaged runtime,
    // symlink, directory or unreadable file into a backup.
    var replacement: [URL: Data]? {
        guard !exists(root) || owned else { return nil }
        var files = [URL: Data]()
        if exists(config) {
            guard let data = regularFile(config) else { return nil }
            if !compatible(data) && !compatible(data, previous: true) && !Self.descriptorOnly.contains(data) { files[config] = data }
        }
        if exists(runtime), regularFile(config).map({ compatible($0) }) != true {
            guard let data = regularFile(runtime) else { return nil }
            files[runtime] = data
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
        if !exists(runtime) {
            let previous = regularFile(config)
            let bytes = try Data(contentsOf: source)
            guard !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
            try bytes.write(to: runtime, options: .withoutOverwriting)
            do {
                let options: Data.WritingOptions = exists(config) ? .atomic : .withoutOverwriting
                try Self.configuration(digest(bytes)).write(to: config, options: options)
            } catch {
                try fm.removeItem(at: runtime)
                throw error
            }
            if let previous, compatible(previous, previous: true), exists(previousRuntime) {
                try fm.removeItem(at: previousRuntime)
            }
        } else if let data = regularFile(config), needsRuntimeUpdate(data) {
            guard let previous = regularFile(runtime),
                  compatible(data) else {
                throw CocoaError(.fileWriteFileExists)
            }
            let bytes = try Data(contentsOf: source)
            guard !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            try bytes.write(to: runtime, options: .atomic)
            do {
                try Self.configuration(digest(bytes)).write(to: config, options: .atomic)
            } catch {
                try previous.write(to: runtime, options: .atomic)
                throw error
            }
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
        if let data = regularFile(config), compatible(data, previous: true), exists(previousRuntime) {
            try fm.removeItem(at: previousRuntime)
        }
        if exists(runtime) { try fm.removeItem(at: runtime) }
        if exists(config) { try fm.removeItem(at: config) }
    }

    static func isNotProtonTool(_ name: String) -> Bool {
        let id = name.lowercased()
        return id == "notproton" || id.hasPrefix("notproton_") || id.hasPrefix("notproton-")
    }

    // Installation is available before any game has been assigned to NotProton.
    static func installationSupported(version: String?, steam: URL) -> Bool {
        if let version, supportsPlugins(version) { return true }
        let tools = steam.deletingLastPathComponent().appendingPathComponent("compatibilitytools.d")
        let entries = (try? FileManager.default.contentsOfDirectory(at: tools, includingPropertiesForKeys: nil)) ?? []
        return entries.contains { tool in
            guard isNotProtonTool(tool.lastPathComponent) else { return false }
            let runner = try? String(contentsOf: tool.appendingPathComponent("run"), encoding: .utf8)
            return runner?.contains("NOTPROTON_PLUGIN_LIBS") == true
        }
    }

    static func supportsPlugins(_ version: String) -> Bool {
        version.compare("1.3.0", options: .numeric) != .orderedAscending
    }
}
