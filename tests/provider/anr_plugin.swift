// SPDX-License-Identifier: MIT
// Assemble ANR as the manager does. Prints the installed bundle hash.
import Foundation

enum Payload {
    static var installRoot: URL { URL(fileURLWithPath: CommandLine.arguments[3]).deletingLastPathComponent() }
}
@main struct Assemble {
    static func main() throws {
        let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        let link = urls[2].appendingPathComponent(ANRPlugin.link).path
        func assemble(_ runtime: URL) throws -> String {
            try ANRPlugin.assemble(from: runtime, template: urls[1], in: urls[2])
            return try FileManager.default.destinationOfSymbolicLink(atPath: link)
        }
        // A new import with the same code must replace the selected build.
        let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: other) }
        try FileManager.default.copyItem(at: urls[0].resolvingSymlinksInPath(), to: other)
        try Data("changed".utf8).write(to: other.appendingPathComponent("extra"))
        let previous = try assemble(other)
        let key = try assemble(urls[0])
        precondition(key != previous)
        let repeated = try assemble(urls[0])
        precondition(repeated == key)
        // Updated app code replaces the build and keeps the converted model.
        let template = other.appendingPathExtension("template")
        defer { try? FileManager.default.removeItem(at: template) }
        try FileManager.default.copyItem(at: urls[1], to: template)
        try Data("notice".utf8).write(to: template.appendingPathComponent("Contents/Resources/Notices.txt"))
        try ANRPlugin.update(template: template, in: urls[2])
        let updated = try FileManager.default.destinationOfSymbolicLink(atPath: link)
        let model = "Contents/Resources/runtime/manifest.json"
        precondition(updated != key && FileManager.default.contentsEqual(
            atPath: urls[2].appendingPathComponent(updated + "/" + model).path,
            andPath: urls[2].appendingPathComponent(key + "/" + model).path))
        try ANRPlugin.update(template: urls[1], in: urls[2])
        let restored = try FileManager.default.destinationOfSymbolicLink(atPath: link)
        precondition(restored == key)
        // Without a plugin, including an import from v5.3, there is nothing to update.
        let empty = urls[2].appendingPathComponent("empty")
        try ANRPlugin.update(template: urls[1], in: empty)
        precondition(!FileManager.default.fileExists(atPath: empty.path))
        let builds = FrameGeneratorPlugin.inventory(in: urls[2])
        precondition(builds.count == 3 && builds.allSatisfy(\.isANR))
        print(key)
    }
}
