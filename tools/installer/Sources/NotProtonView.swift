import SwiftUI

@MainActor
@Observable
final class NotProtonController {
    let library: NativeLibrary
    init(library: NativeLibrary) { self.library = library }
    var supported = false
    var state = NotProtonPlugin.State.absent
    private(set) var builtInOnly = false
    private(set) var needsLegacyRemoval = false
    var showRestartReminder = false
    var busy = false
    var error: String?

    var canUninstall: Bool { state == .installed || state == .repair }

    var showsInstallInLauncher: Bool {
        supported && state == .absent && !builtInOnly &&
            !library.visibleNotProtonGames.contains { !$0.builtInMFXSwitch }
    }

    func ready(_ game: NotProtonGame) -> Bool {
        game.ready(supported: supported, state: state)
    }

    private var plugin: NotProtonPlugin {
        NotProtonPlugin(home: FileManager.default.homeDirectoryForCurrentUser)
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
        let runnerScripts = runners.compactMap { try? String(contentsOf: $0.appendingPathComponent("run"), encoding: .utf8) }
        supported = version.map(NotProtonPlugin.supportsPlugins) == true || runnerScripts.contains {
            $0.contains("NOTPROTON_PLUGIN_LIBS")
        }
        builtInOnly = !runnerScripts.isEmpty && runnerScripts.allSatisfy { $0.contains("np_mfxswitch()") }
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
                showRestartReminder = true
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
                        Text("FSR4Mac didn’t detect DLSS Super Resolution. You can continue setup, but upscaling requires a DLSS option in the game’s graphics settings.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !plugin.ready(game) {
                Section("NotProton") {
                    if plugin.supported && plugin.state == .absent {
                        Text("Install the shared MFXSwitch plugin once, then enable it for each game in Steam.")
                    }
                    installationControls
                }
            }
            if (game.builtInMFXSwitch || plugin.supported) && plugin.state != .conflict {
                Section("Enable MFXSwitch in Steam") {
                    if !game.builtInMFXSwitch || plugin.showRestartReminder {
                        Text("If you just changed the plugin, restart Steam before continuing.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    step(1, Text("In your Steam Library, right-click \(game.name) and choose **Properties**."))
                    step(2, Text("Select **Compatibility** and scroll all the way to the bottom."))
                    if game.builtInMFXSwitch {
                        step(3, Text("Leave **Use the default MFXSwitch provider** enabled. Turn off any separate provider plugin."))
                    } else {
                        step(3, Text("Under **MFXSwitch (FSR4)**, turn on **Use default provider**."))
                    }
                    Text("To use FSR4Mac, select MFXSwitch → Make Default in the app menu.")
                }
            }
            if plugin.ready(game), let error = plugin.error {
                Text(error).foregroundStyle(.red)
            }
        } else if plugin.state == .conflict || (plugin.supported && plugin.state == .repair) || plugin.showsInstallInLauncher {
            Section("NotProton") {
                if plugin.showRestartReminder { restartReminder }
                if plugin.state == .absent {
                    Text("Install the shared MFXSwitch plugin once, then enable it for each game in Steam.")
                }
                installationControls
            }
        } else if let error = plugin.error {
            Text(error).foregroundStyle(.red)
        } else if plugin.showRestartReminder {
            Section("NotProton") { restartReminder }
        }
    }

    private var restartReminder: some View {
        HStack {
            Text("Restart Steam for plugin changes to take effect.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Dismiss") { plugin.showRestartReminder = false }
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
                Text("FSR4Mac will back up \(names) in the same folder and install the included MFXSwitch plugin for all NotProton games.")
            }
            if plugin.replacement == nil {
                Text("Existing plugin files are unmanaged. No files were changed.")
            }
        } else if plugin.needsLegacyRemoval && (game?.builtInMFXSwitch == true ||
            (!plugin.library.notProtonGames.isEmpty && plugin.library.notProtonGames.allSatisfy(\.builtInMFXSwitch))) {
            Button("Remove Legacy Plugin") { plugin.change(.removeLegacy) }.disabled(plugin.busy)
        } else if !plugin.supported {
            Text("Install NotProton 1.3 or later to use the plugin.")
            Link("Get NotProton", destination: URL(string: "https://github.com/NotProtonNot/NotProton/releases")!)
        } else if plugin.supported {
            HStack {
                if plugin.state == .repair {
                    Text("NotProton plugin needs an update")
                } else {
                    Text("MFXSwitch plugin")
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
