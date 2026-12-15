import Foundation
import CryptoKit
import Darwin
import Security
import MachO
import MachO.dyld.utils

extension Notification.Name {
    static let sandboxModeChanged = Notification.Name("org.fsr4mac.sandbox.modeChanged")
}

final class MFXSwitch {
    private let id: String
    let support: URL
    let runtime: URL
    let directory: URL

    init(support: URL, runtime: URL) {
        directory = support.appendingPathComponent("MFXSwitch")
        self.support = support
        self.runtime = runtime
        // A provider ID is a single registry path component. Never infer a missing ID.
        let data = try? Data(contentsOf: runtime.appendingPathComponent("manifest.json"))
        let manifest = data.flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
        if let manifest, manifest.schemaVersion == 2, manifest.id.utf8.count <= 255,
           manifest.id.wholeMatch(of: /[A-Za-z0-9_-]+(?:[.][A-Za-z0-9_-]+)+/) != nil {
            id = manifest.id
        } else {
            id = ""
        }
    }

    var provider: URL { directory.appendingPathComponent("providers/" + id) }
    var selection: URL { directory.appendingPathComponent("default") }
    private var target: String { "providers/" + id }
    private var modeFile: URL { NativeMode.file(in: support) }
    private var fm: FileManager { .default }

    enum Entry: Equatable {
        case missing, ours, previousCopy(String), other(String), blocked
    }

    // readlink also sees a dangling symlink. Never replace a file or directory.
    private func entry(_ url: URL, expected: URL...) -> Entry {
        do {
            let path = try fm.destinationOfSymbolicLink(atPath: url.path)
            let absolute = (path as NSString).isAbsolutePath ? path :
                url.deletingLastPathComponent().appendingPathComponent(path).path
            return expected.contains(where: { $0.path == absolute }) ? .ours : .other(path)
        } catch {
            var info = stat()
            return lstat(url.path, &info) == -1 && errno == ENOENT ? .missing : .blocked
        }
    }

    // Recognize the former ANR registration so an upgrade can repoint it.
    private var anrProvider: URL {
        runtime.deletingLastPathComponent().appendingPathComponent(runtime.lastPathComponent + "ANR")
    }
    var anrDirectory: URL { support.appendingPathComponent("fsr4-native-macos/ANR") }
    var hasANR: Bool { fm.isReadableFile(atPath: anrDirectory.appendingPathComponent("current/manifest.json").path) }
    var registration: Entry {
        guard !id.isEmpty else { return .blocked }
        let link = entry(provider, expected: runtime, anrProvider)
        guard case .other(let path) = link else { return link }
        var info = stat()
        if stat(provider.path, &info) == -1 && errno == ENOENT { return .previousCopy(path) }
        guard let data = try? Data(contentsOf: provider.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              // Recognize our old registration only to replace it in place.
              [1, 2].contains(manifest.schemaVersion), manifest.id == id,
              manifest.overrides.contains("temporal-upscaling") else { return link }
        return .previousCopy(path)
    }
    var current: Entry { entry(selection, expected: provider) }

    func registeredProvider(_ identifier: String) -> URL? {
        guard !identifier.isEmpty, !identifier.hasPrefix("."), !identifier.contains("/"),
              !identifier.utf8.contains(0) else { return nil }
        let url = directory.appendingPathComponent("providers").appendingPathComponent(identifier)
        return entry(url) == .missing ? nil : url
    }

    static func library(in provider: URL) -> URL? {
        let folder = provider.resolvingSymlinksInPath()
        let lib = folder.appendingPathComponent("lib/libMFXSwitchProvider.dylib").resolvingSymlinksInPath()
        let resources = folder.deletingLastPathComponent()
        let contents = resources.deletingLastPathComponent()
        let inFrameworks = resources.lastPathComponent == "Resources" &&
            contents.lastPathComponent == "Contents" && contents.deletingLastPathComponent().pathExtension == "app" &&
            lib.path.hasPrefix(contents.appendingPathComponent("Frameworks").path + "/")
        guard lib.path.hasPrefix(folder.path + "/") || inFrameworks,
              FileManager.default.isReadableFile(atPath: lib.path),
              (try? lib.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return lib
    }

    var mode: NativeMode {
        NativeMode.saved(in: support)
    }

    func setMode(_ mode: NativeMode) throws {
        try fm.createDirectory(at: modeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(mode.rawValue.utf8).write(to: modeFile, options: .atomic)
        NotificationCenter.default.post(name: .sandboxModeChanged, object: nil)
    }

    func registerAtLaunch() throws {
        switch registration {
        case .blocked, .other: return
        case .missing, .ours, .previousCopy: try register()
        }
        if current == .missing { try makeDefault() }
    }

    func installSharedWeights() throws {
        struct Weight: Decodable {
            let bytes: Int
            let sha256: String
        }
        let source = runtime.deletingLastPathComponent().appendingPathComponent("SharedWeights")
        let catalog = try Data(contentsOf: runtime.appendingPathComponent("Notices/mfxswitch_weights.json"))
        let models = try JSONDecoder().decode([String: [String: Weight]].self, from: catalog)
        for (model, files) in models {
            let folder = directory.appendingPathComponent("weights/sha256/\(model)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, weight) in files {
                let input = source.appendingPathComponent(name)
                let data = try Data(contentsOf: input)
                guard data.count == weight.bytes,
                      SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == weight.sha256
                else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: input.path]) }
                let destination = folder.appendingPathComponent(weight.sha256)
                func verifyExisting() throws {
                    var info = stat()
                    guard lstat(destination.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                          info.st_size == data.count, try Data(contentsOf: destination) == data else {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: destination.path])
                    }
                }
                if entry(destination) != .missing {
                    try verifyExisting()
                    continue
                }
                let temp = folder.appendingPathComponent("." + UUID().uuidString)
                try data.write(to: temp, options: .withoutOverwriting)
                defer { _ = unlink(temp.path) }
                if renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
                    guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    try verifyExisting()
                }
            }
        }
    }

    func register() throws {
        let folder = runtime
        guard !id.isEmpty, Self.library(in: folder) != nil,
              let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.id == id, manifest.schemaVersion == 2,
              manifest.overrides.contains("temporal-upscaling")
        else { throw CocoaError(.fileReadCorruptFile) }
        let existing = registration
        switch existing {
        case .missing:
            try fm.createDirectory(at: provider.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: provider.path, withDestinationPath: folder.path)
        case .ours, .previousCopy:
            if entry(provider, expected: folder) == .ours { return }
            // Swap only this app's provider. Leave the user's default link intact.
            let temp = directory.appendingPathComponent("." + UUID().uuidString)
            try fm.createSymbolicLink(atPath: temp.path, withDestinationPath: folder.path)
            defer { _ = unlink(temp.path) }
            guard registration == existing else { throw CocoaError(.fileWriteFileExists) }
            if rename(temp.path, provider.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        default: throw CocoaError(.fileWriteFileExists)
        }
    }

    private struct Manifest: Decodable {
        let schemaVersion: Int
        let id: String
        let name: String
        let overrides: [String]
    }

    // Check the library without loading provider code into the manager.
    private static func isDylib(_ library: URL) -> Bool {
        var dylib = false
        let result = macho_best_slice(library.path) { header, _, _ in
            dylib = header.pointee.filetype == MH_DYLIB
        }
        return result == 0 && dylib
    }

    static func hasPublisherSignature(_ library: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(library as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple generic or anchor trusted" as CFString,
                                             [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures),
                                          requirement) == errSecSuccess
    }

    // Rank the registration itself. The target can predate the symlink by years.
    func replacementProvider(signed: (URL) -> Bool = MFXSwitch.hasPublisherSignature) throws -> String? {
        let providers = provider.deletingLastPathComponent()
        var best: (Int, Int, Int, String)?
        for url in try fm.contentsOfDirectory(at: providers, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            let id = url.lastPathComponent
            guard id.utf8.count <= 255, id.wholeMatch(of: /[A-Za-z0-9_-]+(?:[.][A-Za-z0-9_-]+)+/) != nil else { continue }
            var info = stat()
            guard id != self.id, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else { continue }
            let folder = url.resolvingSymlinksInPath()
            let metadata = folder.appendingPathComponent("manifest.json")
            guard let library = Self.library(in: folder), Self.isDylib(library),
                  (try? metadata.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: metadata),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
                  manifest.id == id, manifest.schemaVersion == 2, !manifest.name.isEmpty,
                  manifest.overrides.contains(where: { ["temporal-upscaling", "denoised-upscaling", "frame-generation"].contains($0) }) else { continue }
            let created = info.st_birthtimespec
            let rank = (signed(library) ? 0 : 1, created.tv_sec, created.tv_nsec, id)
            if let best, best <= rank { continue }
            best = rank
        }
        return best?.3
    }

    private func replaceSelection(with destination: String, expecting previous: Entry) throws {
        let temp = directory.appendingPathComponent("." + UUID().uuidString)
        try fm.createSymbolicLink(atPath: temp.path, withDestinationPath: destination)
        defer { _ = unlink(temp.path) }
        guard current == previous, registration == .ours else { throw CocoaError(.fileWriteFileExists) }
        if rename(temp.path, selection.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    func makeDefault(replacing approved: String? = nil) throws {
        let existing = registration
        if case .previousCopy = existing {
            // The default can already reference our provider ID through an older app.
            let selected = current
            guard selected == .ours || selected == .missing || approved.map({ selected == .other($0) }) == true
            else { throw CocoaError(.fileWriteFileExists) }
            try register()
        }
        guard registration == .ours else { throw CocoaError(.fileNoSuchFile) }
        switch current {
        case .ours: return
        case .missing:
            // Creation fails if another provider claimed the default meanwhile.
            try fm.createSymbolicLink(atPath: selection.path, withDestinationPath: target)
        case .other(let previous) where previous == approved:
            try replaceSelection(with: target, expecting: .other(previous))
        default: throw CocoaError(.fileWriteFileExists)
        }
    }

    func clearDefault() throws {
        guard registration == .ours, current == .ours else { return }
        if let id = try replacementProvider() {
            try replaceSelection(with: "providers/" + id, expecting: .ours)
        } else if current == .ours && registration == .ours {
            try unlinkEntry(selection)
        }
    }

    func unregister() throws {
        guard registration == .ours else { return }
        try clearDefault()
        if registration == .ours { try unlinkEntry(provider) }
    }

    private func unlinkEntry(_ url: URL) throws {
        if unlink(url.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
