import Foundation
import Observation

enum FrameMode: String {
    case metalfx, anr, anr3x
}

/// Installed frame generators and the one games should use. The picker and the
/// manager window share this state.
@MainActor @Observable
final class FrameGenerators {
    struct Import: Identifiable {
        let plugin: FrameGeneratorPlugin
        /// Earlier versions of OmniScale could keep several builds of one plugin.
        let replacing: [FrameGeneratorPlugin]
        var id: String { plugin.id }
    }

    enum Failure: LocalizedError {
        case upscaler, type, invalid, installed, anr
        var errorDescription: String? {
            switch self {
            case .upscaler: String(localized: "This is an upscaler plugin. Install it under Plugins → Manage Upscalers….")
            case .type: String(localized: "Choose a frame generator (.mfxframegen)")
            case .invalid: String(localized: "This frame generator is damaged or incompatible.")
            case .installed: String(localized: "This version is already installed.")
            case .anr: String(localized: "OmniScale builds the ANR plugin itself. Choose Set Up ANR… and import the ANR release.")
            }
        }
    }

    /// Every generator except ANR, which the user imports rather than installs.
    private(set) var installed: [FrameGeneratorPlugin] = []
    private(set) var anr: FrameGeneratorPlugin?
    private(set) var mode = FrameMode.metalfx
    private(set) var selected: FrameGeneratorPlugin?
    /// ANR is still the saved choice, but no usable build is installed. Imports from v5.3 end up here.
    private(set) var needsANR = false
    private(set) var importing = false
    private(set) var failure: String?
    private(set) var selectionFailure: String?
    private(set) var importFailure: String?
    var pending: Import?

    private let store: URL
    private let settings: URL

    init(root: URL = Payload.installRoot) {
        store = root.appendingPathComponent("FrameGenerators")
        settings = root.appendingPathComponent("dist/crossover/fg-settings.conf")
    }

    func refresh() {
        installed = FrameGeneratorPlugin.inventory(in: store).filter { !$0.isANR }
        anr = ANRPlugin.current(in: store)
        let text = try? String(contentsOf: settings, encoding: .utf8)
        let value = text?.split(separator: "\n").first { $0.hasPrefix("mode=") }?.dropFirst(5)
        selected = installed.first { $0.selector == value.map(String.init) }
        let saved = FrameMode(rawValue: String(value ?? "")) ?? .metalfx
        needsANR = anr == nil && saved != .metalfx
        mode = anr == nil ? .metalfx : saved
    }

    func clearFailures() {
        failure = nil
        importFailure = nil
    }

    func select(_ next: FrameMode, plugin: FrameGeneratorPlugin? = nil) {
        do { try write(plugin?.selector ?? next.rawValue); selectionFailure = nil }
        catch { selectionFailure = error.localizedDescription }
        refresh()
    }

    private func write(_ value: String) throws {
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "schema=fsr4.fg.settings.v1\nmode=\(value)\n".write(to: settings, atomically: true, encoding: .utf8)
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); failure = nil }
        catch { failure = error.localizedDescription }
        refresh()
    }

    /// Check the user's file and ask before installing it.
    func inspect(_ url: URL) {
        perform {
            guard url.pathExtension != "mfxplugin" else { throw Failure.upscaler }
            guard url.pathExtension == FrameGeneratorPlugin.pathExtension else { throw Failure.type }
            guard let plugin = try? FrameGeneratorPlugin.open(url) else { throw Failure.invalid }
            guard !plugin.isANR else { throw Failure.anr }
            refresh()
            guard !installed.contains(where: { $0.id == plugin.id }) else { throw Failure.installed }
            pending = Import(plugin: plugin, replacing: installed.filter { $0.manifest.id == plugin.manifest.id })
        }
    }

    /// One build per plugin ID. A game using the old build moves to the new one.
    func install(_ item: Import) {
        perform {
            try item.plugin.install(in: store)
            refresh()
            let old = installed.filter { $0.manifest.id == item.plugin.manifest.id && $0.id != item.plugin.id }
            if old.contains(where: { $0.id == selected?.id }) { try write(item.plugin.selector) }
            for build in old { try FileManager.default.removeItem(at: build.url) }
        }
    }

    /// Turn a generator off before deleting it.
    func remove(_ item: FrameGeneratorPlugin) {
        guard !importing else { return }
        perform {
            if item.isANR {
                if selected == nil, mode != .metalfx { try write(FrameMode.metalfx.rawValue) }
                try ANRPlugin.remove(in: store)
            } else {
                if selected?.id == item.id { try write(FrameMode.metalfx.rawValue) }
                try FileManager.default.removeItem(at: item.url)
            }
        }
    }

    func importANR(from source: URL) {
        guard !importing else { return }
        importing = true
        importFailure = nil
        Task { [store] in
            defer { importing = false; refresh() }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ANRPlugin.install(from: source, in: store)
                }.value
            } catch ANRRuntime.Failure.conversion {
                importFailure = String(localized: "Conversion failed. Choose the complete anr-fg-V.B20-addon.zip or its extracted folder.")
            } catch ANRRuntime.Failure.compiler {
                importFailure = String(localized: "Metal could not compile the ANR shaders. The previous runtime is unchanged.")
            } catch ANRRuntime.Failure.unmanaged {
                importFailure = String(localized: "Another file occupies the ANR installation path. No files were replaced.")
            } catch {
                if error is DecodingError || error is ANRRuntime.Failure || (error as? CocoaError)?.code == .fileReadNoSuchFile {
                    importFailure = String(localized: "Choose the complete anr_runtime_v20 output folder. The runtime is missing, damaged or incompatible.")
                } else {
                    importFailure = error.localizedDescription
                }
            }
        }
    }

    /// An app update can bring new ANR code. The user's converted model is reused.
    func updateANR() async throws {
        guard !importing else { return }
        importing = true
        defer { importing = false; refresh() }
        try await Task.detached(priority: .userInitiated) { [store] in
            try ANRPlugin.update(in: store)
        }.value
    }
}
