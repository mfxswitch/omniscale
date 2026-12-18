import Foundation
import Observation

/// The manager reads metadata through the same validator as the provider.
/// Only games and the separate benchmark helper load approved plugin code.
struct UpscalerPlugin: Decodable, Identifiable, Sendable {
    struct Weight: Decodable, Sendable {
        let modelID: String
        let sha256: String
        let filename: String
        var words: String { filename.split(separator: "-").prefix(3).joined(separator: "-") }
        let bytes: Int
        let name: String?
        let available: Bool?
    }

    let id: String
    let modelID: String
    let name: String
    let version: String?
    let sha256: String
    let experimental: Bool?
    let bundled: Bool?
    let overridesBundle: Bool?
    let adHoc: Bool?
    let team: String?
    let issue: String?
    let minimumAppleGPUFamily: Int?
    let minimumOSVersion: String?
    let weights: [Weight]?
    let missing: [String]?

    var isBenchmarkModel: Bool {
        [.lite, .full, .liteRG, .fullRG].contains(mode)
    }

    static func recommendedModes(in installed: [UpscalerPlugin], hasNeuralAccelerators: Bool) -> [NativeMode] {
        let fsr: [NativeMode] = hasNeuralAccelerators ? [.lite, .full] : []
        return fsr.filter { mode in
            installed.contains { $0.mode == mode && $0.experimental != true }
        }
    }

    var displayName: String { name }
    var mode: NativeMode { .model(modelID) }
    var available: Bool { issue == nil }
    var status: String {
        switch issue {
        case nil: String(localized: "Installed")
        case "gpu": String(localized: "Requires Apple GPU family \(minimumAppleGPUFamily ?? 0)")
        case "os": String(localized: "Requires macOS \(minimumOSVersion ?? "")")
        case "weights": String(localized: "Missing or invalid weights")
        default: String(localized: "Plugin is missing or has changed")
        }
    }

    var signer: String {
        if adHoc == true { return String(localized: "Ad hoc signature · No verified publisher") }
        if let team { return String(localized: "Signing team \(team)") }
        return String(localized: "No verified publisher")
    }
}

struct WeightSet: Identifiable {
    let id: String
    let files: [UpscalerPlugin.Weight]
    let plugins: [UpscalerPlugin]
    var pluginNames: [String] { plugins.map(\.displayName).sorted() }
    var noticeNames: [String] {
        let missing = Set(files.filter { $0.available != true }.map(\.sha256))
        return plugins.filter { plugin in
            plugin.experimental != true && plugin.weights?.contains {
                $0.modelID == id && missing.contains($0.sha256)
            } == true
        }.map(\.displayName).sorted()
    }
    var complete: Bool { files.allSatisfy { $0.available == true } }
    var title: String {
        switch id {
        case "mfx.amd.fsr.4.1.1": "FSR 4 Full"
        case "mfx.amd.fsr.4.1.2": "FSR 4 Lite"
        default: pluginNames.first ?? id
        }
    }
}

@MainActor @Observable
final class UpscalerPlugins {
    struct Import: Identifiable {
        let plugin: UpscalerPlugin
        let source: URL
        var id: String { plugin.sha256 }
    }

    private(set) var installed: [UpscalerPlugin] = []
    private(set) var hasInventory = false
    private(set) var sets: [WeightSet] = []
    var selectedSet: String?
    private(set) var weightMessage: String?
    private(set) var weightImportError: String?
    private(set) var busy = false
    private(set) var writing = false
    private(set) var failure: String?
    var pending: Import?
    var showing = false
    private let tool: String
    private let provider: String

    init(contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents")) {
        tool = contents.appendingPathComponent("Helpers/UpscalerTool").path
        provider = contents.appendingPathComponent("Resources/MFXSwitch").path
    }

    func plugin(for mode: NativeMode) -> UpscalerPlugin? {
        installed.first { $0.mode == mode }
    }

    func resolvedMode(for preference: NativeMode?) -> NativeMode {
        let mode = preference ?? .lite
        guard hasInventory else { return mode }
        switch mode {
        case .system, .v3, .v4, .bbr:
            return mode
        case .full, .lite, .fullRG, .liteRG, .plugin:
            guard let item = plugin(for: mode), item.available,
                  preference != nil || item.experimental != true else { return .system }
            return mode
        }
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await reload()
        }
    }

    func inspect(_ url: URL) {
        guard !busy else { return }
        busy = true
        pending = nil
        Task {
            defer { busy = false }
            guard let data = await call(["inspect", url.path]) else { return }
            guard let candidate = try? JSONDecoder().decode(UpscalerPlugin.self, from: data) else {
                failure = String(localized: "Unable to inspect the upscaler plugin.")
                return
            }
            pending = Import(plugin: candidate, source: url)
        }
    }

    func install(_ item: Import) {
        change(["install", provider, item.source.path, item.plugin.sha256])
    }

    func importWeights(for plugin: UpscalerPlugin, from source: URL) {
        change(["weights", provider, plugin.sha256, source.path])
    }

    func remove(_ plugin: UpscalerPlugin) {
        change(["remove", provider, plugin.id, plugin.sha256])
    }

    private func change(_ arguments: [String]) {
        guard !busy else { return }
        busy = true
        writing = true
        Task {
            defer { busy = false }
            let succeeded = await call(arguments) != nil
            writing = false
            let operationError = failure
            // An archive may add some weights before hitting a conflict.
            if succeeded || arguments.first == "weights" {
                await reload()
                if let operationError { failure = operationError }
            }
        }
    }

    func clearWeightResult() {
        weightMessage = nil
        weightImportError = nil
    }

    func importFiles(_ urls: [URL], completion: (() -> Void)? = nil) {
        let sources = urls.filter(\.isFileURL)
        guard !busy, !sources.isEmpty else { return }
        busy = true
        writing = true
        clearWeightResult()
        Task {
            var errors: [String] = []
            for url in sources {
                if await call(["weight-import", provider, url.path]) == nil, let failure {
                    errors.append(url.lastPathComponent + " — " + failure)
                }
            }
            writing = false
            await reload()
            if !errors.isEmpty { failure = errors.joined(separator: "\n") }
            weightMessage = failure == nil ? String(localized: "Weights imported.") : nil
            // App activation can refresh the inventory as the results window opens.
            weightImportError = failure
            busy = false
            completion?()
        }
    }

    enum ExportScope: String, Sendable {
        case all = "weight-export-all"
        case installed = "weight-export"
    }

    private enum ExportResult: Sendable { case saved, empty, failed }

    func exportWeights(_ scope: ExportScope, to destination: URL) {
        guard !busy else { return }
        busy = true
        writing = true
        failure = nil
        clearWeightResult()
        Task {
            defer { busy = false; writing = false }
            let result = await Task.detached(priority: .userInitiated) { [tool, provider] () -> ExportResult in
                let fm = FileManager.default
                let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    defer { try? fm.removeItem(at: folder) }
                    let command = runCommand(tool, [scope.rawValue, provider, folder.path])
                    guard command.ok else {
                        return command.output.trimmingCharacters(in: .whitespacesAndNewlines) == "empty" ? .empty : .failed
                    }
                    let archive = try Data(contentsOf: folder.appendingPathComponent("set.zip"), options: .mappedIfSafe)
                    try archive.write(to: destination, options: .atomic)
                    return .saved
                } catch { return .failed }
            }.value
            switch result {
            case .saved: weightMessage = String(localized: "Weight set exported.")
            case .empty: weightMessage = String(localized: "No verified weights to export.")
            case .failed: failure = String(localized: "Couldn’t export the weight set. Check the files and destination.")
            }
        }
    }

    private struct Inventory: Decodable {
        let plugins: [UpscalerPlugin]
        let weights: [UpscalerPlugin.Weight]
    }

    private func reload() async {
        guard let data = await call(["weight-list", provider]) else {
            hasInventory = false
            sets = []
            installed = []
            return
        }
        do {
            let inventory = try JSONDecoder().decode(Inventory.self, from: data)
            installed = inventory.plugins
            hasInventory = true
            sets = Dictionary(grouping: inventory.weights, by: \.modelID).map { model, files in
                let users = installed.filter { plugin in
                    plugin.weights?.contains { $0.modelID == model } == true
                }
                return WeightSet(id: model, files: files, plugins: users)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if !sets.contains(where: { $0.id == selectedSet }) {
                selectedSet = sets.first(where: { !$0.complete })?.id ?? sets.first?.id
            }
        } catch {
            hasInventory = false
            sets = []
            installed = []
            failure = String(localized: "Unable to read installed upscaler plugins.")
        }
    }

    private func call(_ arguments: [String]) async -> Data? {
        failure = nil
        let result = await Task.detached(priority: .userInitiated) { [tool] in
            runCommand(tool, arguments)
        }.value
        if result.ok { return Data(result.output.utf8) }
        switch result.output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "dll":
            failure = String(localized: "No matching weight set found. Check the DLL name and version.")
        case "weight":
            failure = String(localized: "No missing weight matched. Check the file size and SHA-256, or choose a weight set with files named by digest.")
        case "weightStore":
            failure = String(localized: "Couldn’t save all weights. Check for conflicting files or missing write access to the shared weights folder.")
        case "invalid":
            failure = String(localized: "Choose a valid, signed .mfxplugin bundle with an upscaler manifest.")
        case "changed":
            failure = String(localized: "The plugin changed. Review it again before continuing.")
        case "duplicate", "identity":
            failure = String(localized: "Another plugin uses this model or plugin ID. Remove it before installing this one.")
        case "permissions", "locked":
            failure = String(localized: "Can’t update plugins. Check that the OmniScale installer has run and that your account can write to the plugin folder.")
        case "catalog":
            failure = String(localized: "Unable to read installed upscaler plugins.")
        default:
            failure = String(localized: "Couldn’t complete the plugin operation.")
        }
        return nil
    }
}
