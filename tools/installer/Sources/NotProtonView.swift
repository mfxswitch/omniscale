import AppKit
import SwiftUI

@MainActor
@Observable
final class NotProtonController {
    let library: NativeLibrary
    init(library: NativeLibrary) { self.library = library }
    var supported = false
    var state = NotProtonPlugin.State.absent
    private(set) var needsLegacyRemoval = false
    private var attemptedLegacyCleanup = false
    var busy = false
    var error: String?

    var canUninstall: Bool { state == .installed || state == .repair }

    func ready(_ game: NotProtonGame) -> Bool {
        game.ready(supported: supported, state: state)
    }

    private var plugin: NotProtonPlugin {
        NotProtonPlugin(home: FileManager.default.homeDirectoryForCurrentUser,
                        source: library.launch.runtime)
    }

    func refresh() {
        let installer = plugin
        state = installer.state
        needsLegacyRemoval = state == .repair && installer.needsLegacyRemoval
        replacement = state == .conflict ? installer.replacement : nil
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.notproton.NotProton")
        let version = url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
        let tools = NativeGames.steam.deletingLastPathComponent().appendingPathComponent("compatibilitytools.d")
        let entries = (try? FileManager.default.contentsOfDirectory(at: tools, includingPropertiesForKeys: nil)) ?? []
        let runners = entries.filter { NativeGames.isNotProtonTool($0.lastPathComponent) }
        supported = version.map(NotProtonPlugin.supportsPlugins) == true || runners.contains { tool in
            let runner = try? String(contentsOf: tool.appendingPathComponent("run"), encoding: .utf8)
            return runner?.contains("NOTPROTON_PLUGIN_LIBS") == true
        }
    }

    func finishedScan() {
        guard !busy else { return }
        refresh()
        guard needsLegacyRemoval, !attemptedLegacyCleanup,
              !CommandLine.arguments.contains("--snapshot"),
              plugin.canRetireLegacy else { return }
        attemptedLegacyCleanup = true
        change(.removeLegacy)
    }

    @discardableResult
    func play(_ game: NotProtonGame) -> Bool {
        refresh()
        guard ready(game) else { return false }
        guard let url = game.launchURL, NativeGames.notProtonGames(scanForDLSS: false).contains(where: { $0.id == game.id }),
              NSWorkspace.shared.open(url) else {
            error = String(localized: "Could not open Steam.")
            library.refresh()
            return false
        }
        error = nil
        return true
    }

    private(set) var replacement: [URL: Data]?

    func revealConflict() {
        NSWorkspace.shared.activateFileViewerSelecting([plugin.conflictLocation])
    }

    enum Change: Sendable, Equatable {
        case install, remove, removeLegacy, replace([URL: Data])
    }

    func change(_ action: Change = .install) {
        guard !busy else { return }
        let installer = plugin
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    switch action {
                    case .install: try installer.install()
                    case .remove: try installer.remove()
                    case .removeLegacy: try installer.removeLegacy()
                    case .replace(let files): try installer.replace(files)
                    }
                }.value
                if action == .remove {
                    for game in library.notProtonGames {
                        UserDefaults.standard.removeObject(forKey: SteamSetupRoute.notProton.key(game.id))
                    }
                    library.refreshConfirmations()
                }
                refresh()
            } catch let failure {
                refresh()
                error = failure.localizedDescription
            }
        }
    }
}

struct NotProtonSection: View {
    let plugin: NotProtonController
    var game: NotProtonGame? = nil
    @State private var pending: [URL: Data]?

    var body: some View {
        if let game {
            if !game.dlssDetected {
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                        Text("OmniScale didn’t detect DLSS Super Resolution. You can continue setup, but upscaling requires a DLSS option in the game’s graphics settings.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !plugin.ready(game) {
                Section("NotProton") {
                    installationControls
                }
            }
            if plugin.supported && plugin.state != .conflict {
                Section("Enable the plugin in Steam") {
                    step(1, Text("In your Steam Library, right-click \(game.name) and choose **Properties**."))
                    step(2, Text("Select **Compatibility** and scroll all the way to the bottom."))
                    step(3, Text("Under **OmniScale MFXSwitch Plugin**, turn on **Use default provider**."))
                    Text("To use OmniScale, select Game Integration → Make Default in the app menu.")
                }
            }
            if plugin.ready(game), let error = plugin.error {
                Text(error).foregroundStyle(.red)
            }
        } else if plugin.state == .conflict || (plugin.supported && (plugin.state == .absent || plugin.state == .repair)) {
            Section("NotProton") {
                installationControls
            }
        } else if let error = plugin.error {
            Text(error).foregroundStyle(.red)
        }
    }

    private func step(_ number: Int, _ instruction: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "\(number).circle.fill").foregroundStyle(.tint)
            instruction.fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var installationControls: some View {
        if plugin.state == .conflict {
            HStack {
                Label("Unrecognized NotProton plugin", systemImage: "exclamationmark.triangle")
                Spacer()
                Button("Show in Finder") { plugin.revealConflict() }
                if let files = plugin.replacement {
                    Button("Replace Plugin…") { pending = files }
                }
            }
            .disabled(plugin.busy)
            .alert("Replace the unrecognized NotProton plugin?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending) { files in
                Button("Replace Plugin", role: .destructive) { plugin.change(.replace(files)) }
                Button("Cancel", role: .cancel) {}
            } message: { files in
                let names = files.keys.map(\.lastPathComponent).sorted().joined(separator: ", ")
                Text("OmniScale will back up \(names) in the same folder and install the plugin for all NotProton games.")
            }
            if plugin.replacement == nil {
                Text("Existing plugin files are unmanaged. No files were changed.")
            }
        } else if !plugin.supported {
            Text("Install NotProton 1.3 or later to use the plugin.")
            Link("Get NotProton", destination: URL(string: "https://github.com/NotProtonNot/NotProton/releases")!)
        } else if plugin.supported {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        if plugin.state == .repair {
                            Text("The OmniScale plugin needs an update")
                        } else {
                            Text("The OmniScale plugin is not installed")
                            Text("After installation, enable it for each game in Steam under Properties → Compatibility.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                Spacer()
                if plugin.busy { ProgressView().controlSize(.small) }
                Button(plugin.state == .absent ? "Install Plugin" : "Update Plugin") { plugin.change() }
            }
            .disabled(plugin.busy)
        }
        if let error = plugin.error { Text(error).foregroundStyle(.red) }
    }
}
