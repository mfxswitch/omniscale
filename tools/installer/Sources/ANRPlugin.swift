import Foundation

/// OmniScale ships ANR's code without a model. Combine it with the runtime the
/// user imported and install the result like any other frame generator.
enum ANRPlugin {
    static let identifier = "org.omniscale.anr"
    static let link = "anr"

    /// The build games load, or nil if ANR is not set up or its files changed.
    static func current(in store: URL = FrameGeneratorPlugin.store) -> FrameGeneratorPlugin? {
        let url = store.appendingPathComponent(link).resolvingSymlinksInPath()
        guard let plugin = try? FrameGeneratorPlugin.inspect(url), plugin.isANR, plugin.id == url.lastPathComponent
        else { return nil }
        return plugin
    }

    /// Delete every build, including the converted model.
    static func remove(in store: URL = FrameGeneratorPlugin.store) throws {
        let fm = FileManager.default
        let current = store.appendingPathComponent(link)
        if (try? fm.destinationOfSymbolicLink(atPath: current.path)) != nil { try fm.removeItem(at: current) }
        for build in FrameGeneratorPlugin.inventory(in: store) where build.isANR { try fm.removeItem(at: build.url) }
    }

    /// Convert the user's release. Nothing but the finished plugin is kept.
    static func install(from release: URL, in store: URL = FrameGeneratorPlugin.store) throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        try ANRRuntime.install(from: release, into: scratch)
        try assemble(from: scratch.appendingPathComponent("current"), in: store)
    }

    /// Give an installed plugin this app's code. It keeps its converted model.
    static func update(template: URL? = nil, in store: URL = FrameGeneratorPlugin.store) throws {
        let runtime = store.appendingPathComponent(link + "/Contents/Resources/runtime")
        guard FileManager.default.fileExists(atPath: runtime.path) else { return }
        try assemble(from: runtime, template: template, in: store)
    }

    /// Does nothing when the installed build already matches.
    static func assemble(from runtime: URL,
                         template: URL? = nil,
                         in store: URL = FrameGeneratorPlugin.store) throws {
        let fm = FileManager.default
        let source = runtime.resolvingSymlinksInPath()
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let bundle = scratch.appendingPathComponent("ANR.mfxframegen")
        try fm.copyItem(at: template ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/ANRPlugin"), to: bundle)
        try fm.copyItem(at: source, to: bundle.appendingPathComponent("Contents/Resources/runtime"))
        let plugin = try FrameGeneratorPlugin.inspect(bundle)
        guard plugin.isANR else { throw CocoaError(.fileReadCorruptFile) }
        try plugin.install(in: store)

        // Switch atomically. Running games keep the build they loaded.
        let current = store.appendingPathComponent(link)
        if let previous = try? fm.destinationOfSymbolicLink(atPath: current.path) {
            if previous == plugin.id { return }
        } else if fm.fileExists(atPath: current.path) { throw ANRRuntime.Failure.unmanaged }
        let next = store.appendingPathComponent("." + UUID().uuidString)
        try fm.createSymbolicLink(atPath: next.path, withDestinationPath: plugin.id)
        guard rename(next.path, current.path) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            try? fm.removeItem(at: next)
            throw POSIXError(code)
        }
    }
}
