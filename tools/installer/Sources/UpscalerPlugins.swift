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
    let path: String?
    let feedURL: String?
    let publicKey: String?
    let sha256: String
    let experimental: Bool?
    let adHoc: Bool?
    let verifiedPublisher: Bool?
    let team: String?
    let issue: String?
    let minimumAppleGPUFamily: Int?
    let minimumOSVersion: String?
    let weights: [Weight]?
    let dllSources: [String: DLLSource]?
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
    // The folder icon identifies local builds. Keep the namespace for model selection.
    var displayModelID: String {
        let prefix = "local."
        guard id.hasPrefix(prefix), modelID.hasPrefix(prefix) else { return modelID }
        return String(modelID.dropFirst(prefix.count))
    }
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
        verifiedPublisher == true ? String(localized: "Verified publisher") : String(localized: "Self signed")
    }
}

struct BenchmarkModel: Identifiable {
    static let baselineRates = [30, 40, 60]

    // Only the upscaling portion of the game's GPU frame time changes.
    static func estimatedFPS(baseline: Int, systemMS: Double, upscalerMS: Double) -> Double? {
        let budget = 1000 / Double(baseline)
        guard systemMS > 0, systemMS <= budget, upscalerMS > 0, upscalerMS.isFinite else { return nil }
        return 1000 / (budget + (upscalerMS - systemMS))
    }

    let mode: NativeMode
    let plugin: UpscalerPlugin?
    var id: String { plugin?.sha256 ?? mode.rawValue }
    var displayName: String { plugin?.displayName ?? mode.name }
    var available: Bool { plugin?.available ?? true }

    static func lineup(_ installed: [UpscalerPlugin], selected: NativeMode, systemVariant: NativeMode?) -> [Self] {
        var models = installed.filter(\.isBenchmarkModel)
            .sorted { $0.displayName < $1.displayName }
            .map { Self(mode: $0.mode, plugin: $0) }
        models.append(Self(mode: .system, plugin: nil))
        guard selected != systemVariant, !models.contains(where: { $0.mode == selected }) else { return models }
        if let plugin = installed.first(where: { $0.mode == selected }) {
            models.append(Self(mode: selected, plugin: plugin))
        } else if [.v3, .v4, .bbr].contains(selected) {
            models.append(Self(mode: selected, plugin: nil))
        }
        return models
    }
}

struct DLLSource: Decodable, Hashable, Sendable {
    struct Build: Decodable, Hashable, Sendable {
        let filename: String
        let version: String?
        let sha256: String?
    }
    let builds: [Build]
    let source: String?
    let path: String?
    private let url: String?
    var link: URL? {
        guard let url, let link = URL(string: url, encodingInvalidCharacters: false),
              link.scheme?.lowercased() == "https", link.host?.isEmpty == false,
              link.user == nil, link.password == nil else { return nil }
        return link
    }
    var onlyDLLs: Bool { builds.allSatisfy { $0.filename.lowercased().hasSuffix(".dll") } }
    var filenames: [String] { Set(builds.map(\.filename)).sorted() }
}

struct WeightSet: Identifiable {
    let id: String
    let files: [UpscalerPlugin.Weight]
    let plugins: [UpscalerPlugin]
    var dllSources: [DLLSource] {
        var seen = Set<DLLSource>()
        return plugins.compactMap { $0.dllSources?[id] }.filter { seen.insert($0).inserted }
    }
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
    // Keep the inspected bytes alive through review and asynchronous installation.
    fileprivate final class Extraction: Sendable {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    struct Import: Identifiable {
        let plugin: UpscalerPlugin
        let source: URL
        let replacing: UpscalerPlugin?
        fileprivate let extraction: Extraction?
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

    private(set) var updating: Set<String> = []
    private(set) var updateStatus: [String: String] = [:]
    private var bundledPlugins: [UpscalerPlugin] = []
    var hasMissingDefaults: Bool {
        // Match the helper's restore rules. A replacement can occupy either identity.
        hasInventory && bundledPlugins.contains { bundled in
            !installed.contains { $0.id == bundled.id || $0.modelID == bundled.modelID }
        }
    }
    private var defaultPublishers: Set<String> = []
    private var preparedDefaults = false
    private var subscriptions: [String: String]
    private let defaults: UserDefaults
    private let updateRoot: URL
    @ObservationIgnored private var drivers: [String: PluginUpdater] = [:]
    private static let subscriptionsKey = "AutomaticPluginUpdates"

    private static let globalKey = "AutomaticPluginUpdatesEnabled"
    private(set) var automaticChoice: Bool?
    var automaticUpdates: Bool { automaticChoice ?? false }

    func setAutomaticUpdates(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.globalKey)
        let changed = enabled != automaticUpdates
        automaticChoice = enabled
        guard changed else { return }
        for (id, driver) in drivers where optedIn(driver.update) {
            if enabled || driver.manual {
                driver.setScheduling(enabled)
            } else {
                stopDriver(id)
                updateStatus[id] = nil
            }
        }
        if enabled { reconcileUpdates() }
    }

    func automatic(_ update: PluginUpdate) -> Bool {
        automaticUpdates && optedIn(update)
    }

    func optedIn(_ update: PluginUpdate) -> Bool {
        if let choice = subscriptions[update.plugin.id] { return choice == update.preference }
        return defaultPublishers.contains(update.preference)
    }

    func setAutomatic(_ enabled: Bool, for update: PluginUpdate) {
        subscriptions[update.plugin.id] = enabled ? update.preference : "off"
        defaults.set(subscriptions, forKey: Self.subscriptionsKey)
        stopDriver(update.plugin.id)
        if automatic(update) { startDriver(update, check: true) }
    }

    func restoreDefaults() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await reload(restore: true)
        }
    }

    private func cleanupRetiredPlugins() async {
        // Best effort. Another account may own the provider store.
        _ = await Task.detached(priority: .utility) { [tool, provider] in
            runCommand(tool, ["cleanup", provider])
        }.value
    }

    private func stopDriver(_ id: String) {
        drivers.removeValue(forKey: id)?.stop()
        updating.remove(id)
    }

    private func reconcileUpdates() {
        let updates = installed.compactMap(PluginUpdate.init)
        for (id, driver) in drivers where !updates.contains(where: {
            $0.plugin.sha256 == driver.update.plugin.sha256 && $0.preference == driver.update.preference
        }) { stopDriver(id) }
        for update in updates where drivers[update.plugin.id] == nil {
            let driver = PluginUpdater(update, root: updateRoot)
            if automatic(update) || FileManager.default.fileExists(atPath: driver.receipt.path) {
                startDriver(update, check: false)
            }
        }
    }

    func checkForUpdate(_ update: PluginUpdate) {
        let id = update.plugin.id
        guard !busy, pending == nil, !updating.contains(id) else { return }
        if let driver = drivers[id] { driver.checkNow() }
        else { startDriver(update, check: true) }
    }

    private func startDriver(_ update: PluginUpdate, check: Bool) {
        let id = update.plugin.id
        let driver = PluginUpdater(update, root: updateRoot)
        driver.setScheduling(automatic(update))
        drivers[id] = driver
        updating.insert(id)
        driver.notify = { [weak self, weak driver] event in
            guard let self, let driver, self.drivers[id] === driver else { return }
            self.updating.remove(id)
            switch event {
            case .ready:
                if !self.automatic(update) { self.stopDriver(id) }
            case .checking:
                self.updating.insert(id)
                self.updateStatus[id] = String(localized: "Checking for updates…")
            case .current: self.updateStatus[id] = String(localized: "Up to date")
            case .failed: self.updateStatus[id] = String(localized: "Couldn’t download the update or read the feed.")
            case .rejected: self.updateStatus[id] = String(localized: "Update verification failed. Current version kept.")
            case .installed(let version):
                self.updating.insert(id)
                self.activate(driver, version: version)
            }
        }
        Task {
            do {
                guard drivers[id] === driver else { return }
                try await driver.start(tool: tool, check: check)
            } catch {
                guard drivers[id] === driver else { return }
                driver.notify?(.rejected)
                stopDriver(id)
            }
        }
    }

    private func activate(_ driver: PluginUpdater, version: String) {
        let update = driver.update, bundle = driver.bundle
        let item = update.plugin
        Task {
            defer {
                if drivers[item.id] === driver {
                    stopDriver(item.id)
                    if automatic(update) { startDriver(update, check: false) }
                }
            }
            do {
                let candidate = try await Task.detached(priority: .utility) { [tool] in
                    let candidate = try update.inspect(bundle, tool: tool)
                    try update.validate(candidate, version: version)
                    return candidate
                }.value
                // Network requests never hold the manager's write lock. Serialize
                // publication with imports, refreshes and other completed downloads.
                while busy { try await Task.sleep(for: .milliseconds(100)) }
                guard pending == nil, installed.contains(where: { $0.sha256 == item.sha256 && $0.id == item.id }),
                      drivers[item.id] === driver else { throw PluginUpdate.Failure.changed }
                busy = true
                writing = true
                defer { busy = false; writing = false }
                let result = await Task.detached { [tool, provider] in
                    runCommand(tool, ["update", provider, bundle.path, candidate.sha256, item.sha256])
                }.value
                guard result.ok else { throw PluginUpdate.Failure.changed }
                try? FileManager.default.removeItem(at: driver.directory)
                await reload()
                updateStatus[item.id] = String(localized: "Updated. Restart games to use the new version.")
            } catch PluginUpdate.Failure.weights {
                updateStatus[item.id] = String(localized: "Update requires additional weights. Current version kept.")
            } catch PluginUpdate.Failure.incompatible {
                updateStatus[item.id] = String(localized: "Update is incompatible with this Mac.")
            } catch PluginUpdate.Failure.changed {
                updateStatus[item.id] = String(localized: "Couldn’t install the update. Refresh and try again.")
            } catch PluginUpdate.Failure.identity {
                updateStatus[item.id] = String(localized: "Update verification failed. Current version kept.")
            } catch {
                updateStatus[item.id] = String(localized: "Couldn’t download the update or read the feed.")
            }
        }
    }

    init(contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents"),
         defaults: UserDefaults = .standard, updateRoot: URL? = nil) {
        self.defaults = defaults
        automaticChoice = defaults.object(forKey: Self.globalKey) as? Bool
        self.updateRoot = updateRoot ?? URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "OmniScale")
            .appendingPathComponent("PluginUpdates")
            .appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)
        subscriptions = defaults.dictionary(forKey: Self.subscriptionsKey) as? [String: String] ?? [:]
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
            let extraction = url.pathExtension.lowercased() == "zip" ? Extraction() : nil
            let arguments = extraction.map { ["unpack", url.path, $0.folder.path] } ?? ["inspect", url.path]
            guard let data = await call(arguments) else { return }
            guard let candidate = try? JSONDecoder().decode(UpscalerPlugin.self, from: data) else {
                failure = String(localized: "Unable to inspect the upscaler plugin.")
                return
            }
            let source: URL
            if let extraction {
                guard let paths = try? FileManager.default.contentsOfDirectory(at: extraction.folder,
                        includingPropertiesForKeys: nil), paths.count == 1 else {
                    failure = String(localized: "Unable to inspect the upscaler plugin.")
                    return
                }
                source = paths[0]
            } else {
                source = url
            }
            let previous = installed.first { $0.id == candidate.id }
            pending = Import(plugin: candidate, source: source, replacing: previous, extraction: extraction)
        }
    }

    func install(_ item: Import) {
        change(["install-file", provider, item.source.path, item.plugin.sha256, item.replacing?.sha256 ?? ""],
               retaining: item.extraction)
    }

    func prepare(_ releases: [PluginRelease]) async throws -> [ReviewedPlugin] {
        var reviewed: [ReviewedPlugin] = []
        for release in releases {
            try Task.checkCancellation()
            let item = try await release.prepare(tool: tool, installed: installed)
            guard !reviewed.contains(where: { $0.id == item.id || $0.plugin.modelID == item.plugin.modelID })
            else { throw DiscoveryError.duplicate }
            reviewed.append(item)
        }
        return reviewed
    }

    func installReviewed(_ items: [ReviewedPlugin]) async -> Bool {
        guard !busy, pending == nil, !items.isEmpty else { return false }
        // Independently reviewed feeds can still conflict when installed together.
        guard Set(items.map(\.id)).count == items.count,
              Set(items.map { $0.plugin.modelID }).count == items.count else {
            failure = DiscoveryError.duplicate.localizedDescription
            return false
        }
        busy = true
        writing = true
        defer { busy = false; writing = false }
        var errors: [String] = []
        for item in items {
            if await call(["install", provider, item.source.path, item.plugin.sha256]) == nil {
                errors.append(item.plugin.displayName + " — " + (failure ?? String(localized: "Unable to inspect the upscaler plugin.")))
            }
        }
        await reload()
        if !errors.isEmpty { failure = errors.joined(separator: "\n") }
        return true
    }

    func importWeights(for plugin: UpscalerPlugin, from source: URL) {
        change(["weights", provider, plugin.sha256, source.path])
    }

    func remove(_ plugin: UpscalerPlugin) {
        change(["remove", provider, plugin.id, plugin.sha256])
    }

    private func change(_ arguments: [String], retaining extraction: Extraction? = nil) {
        guard !busy else { return }
        busy = true
        writing = true
        Task {
            defer { busy = false }
            let succeeded = await call(arguments) != nil
            withExtendedLifetime(extraction) {}
            writing = false
            if succeeded && arguments.first == "remove" {
                stopDriver(arguments[2])
                if subscriptions[arguments[2]] != "off" {
                    subscriptions.removeValue(forKey: arguments[2])
                    defaults.set(subscriptions, forKey: Self.subscriptionsKey)
                }
                updateStatus[arguments[2]] = nil
            }
            let operationError = failure
            // An archive may add some weights before hitting a conflict.
            if succeeded || arguments.first == "weights" || arguments.first == "install-file" {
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

    private func reload(restore: Bool = false) async {
        var setupFailure: String?
        if !preparedDefaults || restore {
            if !preparedDefaults { await cleanupRetiredPlugins() }
            if let data = await call([restore ? "restore" : "seed", provider]),
               let seeds = try? JSONDecoder().decode([UpscalerPlugin].self, from: data) {
                bundledPlugins = seeds
                defaultPublishers = Set(seeds.compactMap { PluginUpdate($0)?.preference })
                preparedDefaults = true
            } else {
                // A read-only account can still use an existing installation.
                setupFailure = failure ?? String(localized: "Unable to read installed upscaler plugins.")
            }
        }
        guard let data = await call(["weight-list", provider]) else {
            hasInventory = false
            sets = []
            installed = []
            return
        }
        do {
            let inventory = try JSONDecoder().decode(Inventory.self, from: data)
            failure = setupFailure
            installed = inventory.plugins
            reconcileUpdates()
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
            // Open the user-selected file in the app. The helper may not
            // have access to the same path when it runs.
            if arguments.first == "weight-import", let path = arguments.last,
               !["zip", "weightset"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) {
                let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { return CommandResult(status: 1, output: "dllRead") }
                let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                return runCommand(tool, ["weight-import-file", arguments[1], URL(fileURLWithPath: path).lastPathComponent], input: input)
            }
            return runCommand(tool, arguments)
        }.value
        if result.ok { return Data(result.output.utf8) }
        switch result.output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "dllRead":
            failure = String(localized: "Couldn’t read the selected file. Check file access and make sure the download is complete.")
        case "dllPlugins":
            failure = String(localized: "No installed plugin declares DLL weights. Install the upscaler plugin first.")
        case "dll":
            failure = String(localized: "No matching weight set found. Check the DLL name and version.")
        case "weight":
            failure = String(localized: "No missing weight matched. Check the file size and SHA-256, or choose a weight set with files named by digest.")
        case "weightStore":
            failure = String(localized: "Couldn’t save all weights. Check for conflicting files or missing write access to the shared weights folder.")
        case "invalid":
            failure = String(localized: "Choose a signed .mfxplugin bundle or a ZIP containing one at the top level.")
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
