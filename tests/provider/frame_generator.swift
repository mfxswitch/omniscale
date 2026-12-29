// SPDX-License-Identifier: MIT
// Run in a temporary home. Exercise the same install path as the SwiftUI picker.
import Foundation

enum Payload {
    static var installRoot: URL { URL(fileURLWithPath: CommandLine.arguments[2]) }
}
@main struct TestInstall {
    static func main() throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let item = try FrameGeneratorPlugin.open(source)
        try item.install()
        try item.install()
        let installed = FrameGeneratorPlugin.inventory()
        precondition(installed.count == 1 && installed[0].id == item.id)
        let upscaler = source.deletingPathExtension().appendingPathExtension("mfxplugin")
        try FileManager.default.copyItem(at: source, to: upscaler)
        defer { try? FileManager.default.removeItem(at: upscaler) }
        precondition((try? FrameGeneratorPlugin.inspect(upscaler)) != nil && (try? FrameGeneratorPlugin.open(upscaler)) == nil)
        // Resources are part of the identity and are installed too.
        let variant = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: variant) }
        try FileManager.default.copyItem(at: source, to: variant)
        try Data("model".utf8).write(to: variant.appendingPathComponent("Contents/Resources/model.bin"))
        if FileManager.default.fileExists(atPath: variant.appendingPathComponent(FrameGeneratorPlugin.info).path) {
            // Bundles with an Info.plist seal their resources.
            precondition((try? FrameGeneratorPlugin.inspect(variant)) == nil)
            let sign = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["-fs", "-", variant.path])
            sign.waitUntilExit()
            precondition(sign.terminationStatus == 0)
        }
        let changed = try FrameGeneratorPlugin.inspect(variant)
        precondition(changed.id != item.id)
        try changed.install()
        let copy = FrameGeneratorPlugin.store.appendingPathComponent(changed.id)
        precondition(FileManager.default.fileExists(atPath: copy.appendingPathComponent("Contents/Resources/model.bin").path))
        // A damaged copy is repaired by installing the same build again.
        try Data("other".utf8).write(to: copy.appendingPathComponent("Contents/Resources/model.bin"))
        precondition(FrameGeneratorPlugin.inventory().count == 1)
        try changed.install()
        precondition(FrameGeneratorPlugin.inventory().count == 2)
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.createSymbolicLink(at: variant.appendingPathComponent("Contents/Resources/link"), withDestinationURL: source)
        precondition((try? FrameGeneratorPlugin.inspect(variant)) == nil)
        let settings = Payload.installRoot.appendingPathComponent("dist/crossover/fg-settings.conf")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "schema=fsr4.fg.settings.v1\nmode=\(item.selector)\n".write(to: settings, atomically: true, encoding: .utf8)
    }
}
