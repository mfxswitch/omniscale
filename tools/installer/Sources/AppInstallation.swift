import Darwin
import Foundation

/// Stage a complete bundle on the destination volume before changing the installed app.
struct AppInstallation {
    static func name(of bundle: Bundle?) -> String {
        bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String == "OmniScale Local" ? "OmniScale Local" : "OmniScale"
    }

    static let appName = name(of: .main)
    let source: URL
    let destination: URL
    private let previous: ino_t?
    private let original: ino_t
    var replacesApp: Bool { previous != nil }

    private static func directoryID(_ url: URL) throws -> ino_t? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileWriteFileExists) }
        return info.st_ino
    }

    init?(source: URL, applications: URL = URL(fileURLWithPath: "/Applications")) throws {
        let source = source.resolvingSymlinksInPath()
        let applications = applications.resolvingSymlinksInPath()
        guard source.pathExtension == "app", !source.path.hasPrefix(applications.path + "/"),
              let id = try Self.directoryID(source) else { return nil }
        self.source = source
        original = id
        destination = applications.appendingPathComponent(Self.name(of: Bundle(url: source)) + ".app")
        previous = try Self.directoryID(destination)
        // Older Local apps shared the release bundle ID. Allow in-place upgrades.
        let installedID = Bundle(url: destination)?.bundleIdentifier
        let local = destination.lastPathComponent == "OmniScale Local.app"
        if previous != nil && installedID != "org.fsr4mac.installer" &&
            !(local && installedID == "org.fsr4mac.installer.local") {
            throw CocoaError(.fileWriteFileExists)
        }
    }

    func installAndOpen(recycle: @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }, open: @MainActor (URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                               appropriateFor: destination, create: true)
        let copy = stage.appendingPathComponent(destination.lastPathComponent)
        var preserveBackup = false
        defer { if !preserveBackup { try? fm.removeItem(at: stage) } }
        try fm.copyItem(at: source, to: copy)
        let staged = try Self.directoryID(copy)
        guard try Self.directoryID(destination) == previous else { throw CocoaError(.fileWriteFileExists) }
        let flags = UInt32(replacesApp ? RENAME_SWAP : RENAME_EXCL)
        guard renamex_np(copy.path, destination.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            try await open(destination)
        } catch {
            // On failure, put the previous installation back. Never discard a failed rollback.
            if (try? Self.directoryID(destination)) != staged ||
                renamex_np(destination.path, copy.path, flags) != 0 { preserveBackup = replacesApp }
            throw error
        }
        if replacesApp {
            do { try recycle(copy) }
            catch { preserveBackup = true }
        }
        // Disk images and translocated copies can be read-only.
        if (try? Self.directoryID(source)) == original {
            try? recycle(source)
        }
    }
}
