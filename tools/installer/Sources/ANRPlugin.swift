import Foundation

/// OmniScale ships ANR's code without a model. Combine it with the runtime the
/// user imported and install the result like any other frame generator.
enum ANRPlugin {
    static let identifier = "org.omniscale.anr"
    static let link = "anr"

    /// Does nothing when the installed build already matches. The app calls this
    /// at launch, so an update replaces the code without another import.
    static func assemble(from runtime: URL,
                         template: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/ANRPlugin"),
                         in store: URL = FrameGeneratorPlugin.store) throws {
        let fm = FileManager.default
        let source = runtime.resolvingSymlinksInPath()
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let bundle = scratch.appendingPathComponent("ANR.mfxplugin")
        try fm.copyItem(at: template, to: bundle)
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
