import Foundation

@main struct AppInstallationTest {
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let source = root.appendingPathComponent("Downloads/OmniScale.app")
        let target = apps.appendingPathComponent("OmniScale.app")
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        func create(_ url: URL, _ version: String, name: String = "OmniScale",
                    id: String = "org.fsr4mac.installer") throws {
            let contents = url.appendingPathComponent("Contents")
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = ["CFBundleName": name, "CFBundleIdentifier": id, "CFBundleVersion": version,
                         "CFBundlePackageType": "APPL", "CFBundleExecutable": "OmniScale"]
            try PropertyListEncoder().encode(plist).write(to: contents.appendingPathComponent("Info.plist"))
            try Data(version.utf8).write(to: contents.appendingPathComponent("payload"))
            try fm.createSymbolicLink(atPath: url.appendingPathComponent("link").path,
                                      withDestinationPath: "Contents/payload")
        }
        func version(_ url: URL) -> String? {
            try? String(contentsOf: url.appendingPathComponent("link"), encoding: .utf8)
        }
        let recycle: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
        try create(source, "1")
        let fresh = try AppInstallation(source: source, applications: apps)!
        precondition(!fresh.replacesApp)
        try await fresh.installAndOpen(recycle: recycle) { url in
            precondition(version(url) == "1" && version(source) == "1")
        }
        precondition(version(target) == "1" && !fm.fileExists(atPath: source.path))
        let installed = try AppInstallation(source: target, applications: apps)
        precondition(installed == nil)
        let local = root.appendingPathComponent("Downloads/Renamed.app")
        try create(local, "local", name: "OmniScale Local")
        let localInstall = try AppInstallation(source: local, applications: apps)!
        precondition(!localInstall.replacesApp && localInstall.destination.lastPathComponent == "OmniScale Local.app")
        try await localInstall.installAndOpen(recycle: recycle) { url in
            precondition(version(url) == "local" && version(target) == "1")
        }
        // Upgrade both a legacy shared-ID install and an isolated Local install.
        for build in ["local2", "local3"] {
            try create(local, build, name: "OmniScale Local", id: "org.fsr4mac.installer.local")
            let next = try AppInstallation(source: local, applications: apps)!
            precondition(next.replacesApp)
            try await next.installAndOpen(recycle: recycle) { url in
                precondition(version(url) == build && version(target) == "1")
            }
        }
        try create(source, "2")
        let update = try AppInstallation(source: source, applications: apps)!
        precondition(update.replacesApp)
        do {
            try await update.installAndOpen(recycle: recycle) { url in
                precondition(version(url) == "2")
                throw CancellationError()
            }
            fatalError("Open should have failed")
        } catch is CancellationError {}
        precondition(version(target) == "1" && version(source) == "2")
        try await update.installAndOpen(recycle: recycle) { url in precondition(version(url) == "2") }
        precondition(version(target) == "2" && !fm.fileExists(atPath: source.path))
        try create(source, "3")
        try fm.removeItem(at: target)
        try fm.createSymbolicLink(at: target, withDestinationURL: source)
        do {
            _ = try AppInstallation(source: source, applications: apps)
            fatalError("Do not replace a symlink")
        } catch CocoaError.fileWriteFileExists {}
        print("App installation, replacement, rollback and symlink checks passed")
    }
}
