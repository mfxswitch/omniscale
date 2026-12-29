// SPDX-License-Identifier: MIT
import Foundation
import CryptoKit

// Run the Swift controller against the actual helper in a private package.
@main @MainActor
enum ManagerTest {
    static func main() async throws {
        if CommandLine.arguments[1] == "--key" {
            let key = Curve25519.Signing.PrivateKey()
            print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
            return
        }
        if CommandLine.arguments[1] == "--release" { return try await exerciseRelease(CommandLine.arguments) }
        if CommandLine.arguments[1] == "--discover" { return try await exerciseDiscovery(CommandLine.arguments) }
        if CommandLine.arguments[1] == "--generator-updates" { return try await exerciseGeneratorUpdates(CommandLine.arguments) }
        if CommandLine.arguments[1] == "--updates" { return try await exerciseUpdates(CommandLine.arguments) }
        let customID = "org.example.custom"
        func fixture(_ id: String, experimental: Bool = false) throws -> UpscalerPlugin {
            let data = try JSONSerialization.data(withJSONObject: [
                "id": id, "modelID": id, "name": id == customID ? "Name from manifest" : id, "sha256": "test", "experimental": experimental
            ])
            return try JSONDecoder().decode(UpscalerPlugin.self, from: data)
        }
        let models = try [fixture("mfx.amd.fsr.4.1.2"), fixture("mfx.amd.fsr.4.1.1"),
                          fixture("fsr.4.1.1.rg"), fixture(customID)]
        let plugin = try fixture(customID)
        func lineup(_ selected: NativeMode) -> [NativeMode] {
            BenchmarkModel.lineup(models, selected: selected, systemVariant: .v4).map(\.mode)
        }
        let baseline = lineup(.system)
        precondition(baseline.count == 4 && Set(baseline) == [.full, .lite, .fullRG, .system])
        precondition(lineup(.full) == baseline && lineup(.v4) == baseline)
        precondition(lineup(.bbr) == baseline + [.bbr])
        precondition(lineup(plugin.mode) == baseline + [plugin.mode])
        precondition(BenchmarkModel.lineup([], selected: .system, systemVariant: nil).map(\.mode) == [.system])
        precondition(plugin.displayName == "Name from manifest" && !plugin.isBenchmarkModel)
        precondition(WeightSet(id: customID, files: [], plugins: [plugin]).title == plugin.displayName)
        precondition(UpscalerPlugin.recommendedModes(in: models, hasNeuralAccelerators: true) == [.lite, .full])
        precondition(UpscalerPlugin.recommendedModes(in: models, hasNeuralAccelerators: false) == [])
        let flagged = try [fixture("mfx.amd.fsr.4.1.2", experimental: true)]
        precondition(UpscalerPlugin.recommendedModes(in: flagged, hasNeuralAccelerators: true).isEmpty)
        let args = CommandLine.arguments
        let plugins = UpscalerPlugins(contents: URL(fileURLWithPath: args[1]))
        func waitForHelper() async throws {
            for _ in 0..<500 {
                if !plugins.busy { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            fatalError("Plugin helper did not finish")
        }
        let selected = NativeMode.plugin("model.a")
        precondition(plugins.resolvedMode(for: selected) == selected)
        plugins.refresh()
        try await waitForHelper()
        precondition(plugins.failure == nil && plugins.installed.isEmpty)
        precondition(plugins.resolvedMode(for: selected) == .system)
        precondition(plugins.resolvedMode(for: nil) == .system)
        for mode in [NativeMode.system, .v3, .v4, .bbr] {
            precondition(plugins.resolvedMode(for: mode) == mode)
        }
        plugins.inspect(URL(fileURLWithPath: args[5]))
        try await waitForHelper()
        precondition(plugins.pending == nil && plugins.failure != nil && plugins.installed.isEmpty)
        let zip = URL(fileURLWithPath: args[4])
        plugins.inspect(zip)
        try await waitForHelper()
        let cancelledPath = plugins.pending!.source.deletingLastPathComponent()
        plugins.pending = nil
        precondition(!FileManager.default.fileExists(atPath: cancelledPath.path))
        plugins.inspect(zip)
        try await waitForHelper()
        let staged = plugins.pending!.source
        precondition(staged.pathExtension == "mfxplugin" && plugins.installed.isEmpty)
        plugins.install(plugins.pending!)
        plugins.pending = nil
        try await waitForHelper()
        precondition(plugins.failure == nil && plugins.installed.count == 1)
        precondition(!FileManager.default.fileExists(atPath: staged.path))
        precondition(FileManager.default.fileExists(atPath: zip.path))
        plugins.remove(plugins.installed[0])
        try await waitForHelper()
        plugins.inspect(URL(fileURLWithPath: args[2]))
        try await waitForHelper()
        let candidate = plugins.pending!
        precondition(candidate.replacing == nil)
        precondition(candidate.plugin.experimental == true)
        precondition(candidate.plugin.adHoc == true && !candidate.plugin.available)
        precondition(plugins.installed.isEmpty)
        plugins.install(candidate)
        try await waitForHelper()
        let item = plugins.installed.first!
        precondition(item.experimental == true)
        precondition(item.issue == "weights" && item.mode == .plugin("model.a"))
        plugins.inspect(candidate.source)
        try await waitForHelper()
        precondition(plugins.pending?.replacing?.sha256 == item.sha256)
        plugins.pending = nil // Cancel the review.
        precondition(plugins.installed.map { $0.sha256 } == [item.sha256])
        let incomplete = plugins.sets[0]
        let source = incomplete.dllSources.first!
        precondition(source.filenames == ["alt.dll", "test.dll"] && source.link?.host == "example.org")
        precondition(source.builds[1].sha256 == nil && source.path == "bin/test.dll")
        for unsafe in ["file:///tmp/unsafe", "http://example.org", "https://name@example.org"] {
            let hint = try JSONDecoder().decode(DLLSource.self, from: JSONSerialization.data(withJSONObject:
                ["builds": [["filename": "test.dll"]], "url": unsafe] as [String: Any]))
            precondition(hint.link == nil)
        }
        precondition(incomplete.noticeNames.isEmpty && incomplete.pluginNames == [item.displayName])
        let stable = try JSONDecoder().decode(UpscalerPlugin.self, from: JSONSerialization.data(withJSONObject: [
            "id": "stable", "modelID": "stable", "name": "Stable", "sha256": "test",
            "dllSources": [incomplete.id: ["source": "Example SDK", "url": "https://example.org/sdk",
                "path": "bin/test.dll", "builds": [["filename": "test.dll", "version": "1.2",
                "sha256": String(repeating: "a", count: 64)], ["filename": "alt.dll"]]] as [String: Any]],
            "weights": incomplete.files.map { ["modelID": $0.modelID, "sha256": $0.sha256,
                                              "filename": $0.filename, "bytes": $0.bytes] as [String: Any] }
        ]))
        let shared = WeightSet(id: incomplete.id, files: incomplete.files, plugins: [item, stable])
        precondition(shared.dllSources == [source])
        precondition(shared.noticeNames == ["Stable"])
        plugins.importWeights(for: item, from: URL(fileURLWithPath: args[3]))
        try await waitForHelper()
        precondition(plugins.failure == nil && plugins.plugin(for: item.mode)?.available == true)
        precondition(plugins.sets.count == 1 && plugins.sets[0].complete)
        precondition(plugins.resolvedMode(for: selected) == selected)
        let folder = URL(fileURLWithPath: args[1]).deletingLastPathComponent()
        let archive = folder.appendingPathComponent("manager.zip.weightset")
        plugins.exportWeights(.installed, to: archive)
        try await waitForHelper()
        precondition(plugins.failure == nil && FileManager.default.fileExists(atPath: archive.path))
        let file = plugins.sets[0].files[0]
        let path = folder.appendingPathComponent("weights/sha256").appendingPathComponent(file.modelID)
            .appendingPathComponent(file.filename)
        try FileManager.default.removeItem(at: path)
        plugins.refresh()
        try await waitForHelper()
        precondition(!plugins.sets[0].complete && plugins.installed[0].issue == "weights")
        precondition(plugins.resolvedMode(for: selected) == .system)
        let dll = URL(fileURLWithPath: args[3]).deletingLastPathComponent().appendingPathComponent("selected.DLL")
        plugins.importFiles([dll])
        try await waitForHelper()
        precondition(plugins.weightImportError != nil)
        try Data("MZ-test".utf8).write(to: dll)
        plugins.importFiles([dll])
        try await waitForHelper()
        precondition(plugins.weightImportError == nil && plugins.sets[0].complete)
        try FileManager.default.removeItem(at: path)
        plugins.refresh()
        try await waitForHelper()
        let remote = URL(string: "https://example.invalid/weights.zip")!
        plugins.importFiles([remote])
        precondition(!plugins.busy)
        var completed = false
        plugins.importFiles([folder.appendingPathComponent("missing.bin")]) { completed = true }
        try await waitForHelper()
        precondition(completed && plugins.weightImportError != nil)
        plugins.refresh()
        try await waitForHelper()
        precondition(plugins.weightImportError != nil)
        completed = false
        plugins.importFiles([remote, archive]) { completed = true }
        try await waitForHelper()
        precondition(plugins.weightMessage != nil && plugins.weightImportError == nil)
        precondition(completed && plugins.failure == nil && plugins.sets[0].complete && plugins.installed[0].available)
        plugins.remove(item)
        try await waitForHelper()
        precondition(plugins.failure == nil && plugins.installed.isEmpty)
        precondition(plugins.resolvedMode(for: selected) == .system)
        let failed = UpscalerPlugins(contents: folder.appendingPathComponent("nonexistent"))
        failed.refresh()
        while failed.busy { try await Task.sleep(for: .milliseconds(20)) }
        precondition(failed.failure != nil && failed.resolvedMode(for: selected) == selected)
        print("Swift manager inspection, approval, weight import and removal passed")
    }
}
