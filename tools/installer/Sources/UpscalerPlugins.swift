import Foundation
import Observation

/// The manager reads metadata through the same validator as the provider.
/// Only the game process loads approved executable code.
struct UpscalerPlugin: Decodable, Identifiable, Sendable {
    struct Weight: Decodable, Sendable {
        let modelID: String
        let sha256: String
        let filename: String
        let bytes: Int
        let name: String?
    }

    let id: String
    let modelID: String
    let name: String
    let version: String?
    let sha256: String
    let bundled: Bool?
    let overridesBundle: Bool?
    let adHoc: Bool?
    let team: String?
    let issue: String?
    let minimumAppleGPUFamily: Int?
    let minimumOSVersion: String?
    let weights: [Weight]?
    let missing: [String]?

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

@MainActor @Observable
final class UpscalerPlugins {
    struct Import: Identifiable {
        let plugin: UpscalerPlugin
        let source: URL
        var id: String { plugin.sha256 }
    }

    private(set) var installed: [UpscalerPlugin] = []
    private(set) var busy = false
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
        Task {
            defer { busy = false }
            let succeeded = await call(arguments) != nil
            let operationError = failure
            // An archive may add some weights before hitting a conflict.
            if succeeded || arguments.first == "weights" {
                await reload()
                if let operationError { failure = operationError }
            }
        }
    }

    private func reload() async {
        guard let data = await call(["list", provider]) else {
            installed = []
            return
        }
        do {
            installed = try JSONDecoder().decode([UpscalerPlugin].self, from: data)
        } catch {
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
            failure = String(localized: "Can’t update plugins. Check that the FSR4Mac installer has run and that your account can write to the plugin folder.")
        case "catalog":
            failure = String(localized: "Unable to read installed upscaler plugins.")
        default:
            failure = String(localized: "Couldn’t complete the plugin operation.")
        }
        return nil
    }
}
