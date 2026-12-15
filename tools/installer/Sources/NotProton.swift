import Foundation

struct NotProtonGame: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let installation: URL
    var dlssDetected = false
    var builtInMFXSwitch = false
    var isShortcut = false
    func ready(supported: Bool, state: NotProtonPlugin.State) -> Bool {
        builtInMFXSwitch ? state == .absent || state == .installed : supported && state == .installed
    }

    var launchURL: URL? {
        guard let number = UInt32(id), number > 0 else { return nil }
        // Steam launches non-Steam shortcuts by 64-bit game ID rather than 32-bit AppID.
        let gameID = isShortcut ? (UInt64(number) << 32) | 0x0200_0000 : UInt64(number)
        return URL(string: "steam://rungameid/\(gameID)")
    }
}

/// One shared descriptor across providers. The private runtime is migration-only.
/// Steam owns activation of the switch for each AppID.
struct NotProtonPlugin: Sendable {
    let home: URL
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

    // Version the descriptor independently of any provider or app build.
    // NotProton evaluates requires in order at game launch.
    private static let version = 2
    private static let prefix = "# MFXSwitch NotProton plugin v"
    static let configuration = descriptor(version: version, group: "MFXSwitch (FSR4)")
    private static let original = descriptor(version: 1, group: "MFXSwitch")

    private static func descriptor(version: Int, group: String) -> Data {
        Data("""
        \(prefix)\(version)
        [NOTPROTON_MFXSWITCH_DEFAULT]
        name = MFXSwitch
        label = Use default provider
        description = Load the default MFXSwitch provider for MetalFX.
        group = \(group)
        inject = 1
        requires = Library/Application Support/MFXSwitch/default/lib/libMFXSwitch.dylib
        requires = /Library/Application Support/MFXSwitch/default/lib/libMFXSwitch.dylib
        env = MFXSWITCH_NOTPROTON=1

        """.utf8)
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

    // Accept newer revisions with the same directives. A version comment alone
    // cannot establish compatibility with an edited injection configuration.
    private func compatible(_ data: Data) -> Bool {
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", maxSplits: 1)
        guard lines.count == 2, lines[0].hasPrefix(Self.prefix),
              let version = Int(lines[0].dropFirst(Self.prefix.count)), version >= Self.version else { return false }
        return Self.configuration.drop(while: { $0 != 10 }).dropFirst().elementsEqual(lines[1].utf8)
    }

    var state: State {
        let legacy = legacyState
        guard exists(config) else { return legacy }
        guard let data = regularFile(config) else { return .conflict }
        if data == Self.original { return legacy == .conflict ? .conflict : .repair }
        guard compatible(data) else { return .conflict }
        return legacy == .absent ? .installed : legacy
    }

    var conflictLocation: URL {
        if exists(root) && !owned { return root }
        return legacyState == .conflict ? legacyConfig : config
    }

    // Capture the files shown at confirmation. Never move an unmanaged runtime,
    // symlink, directory or unreadable file into a backup.
    var replacement: [URL: Data]? {
        guard !exists(root) || owned else { return nil }
        var files = [URL: Data]()
        if exists(config) {
            guard let data = regularFile(config) else { return nil }
            if data != Self.original && !compatible(data) { files[config] = data }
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
        if !exists(config) {
            try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
            try Self.configuration.write(to: config, options: .withoutOverwriting)
        } else if regularFile(config) == Self.original {
            try Self.configuration.write(to: config, options: .atomic)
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
        if exists(config) { try fm.removeItem(at: config) }
    }

    static func supportsPlugins(_ version: String) -> Bool {
        version.compare("1.3.0", options: .numeric) != .orderedAscending
    }
}
