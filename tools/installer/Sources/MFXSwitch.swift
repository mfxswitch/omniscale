import Foundation
import CryptoKit
import Darwin
import Security
import MachO
import MachO.dyld.utils

extension Notification.Name {
    static let sandboxModeChanged = Notification.Name(ProviderChannels.notifications + ".sandbox.modeChanged")
}

final class MFXSwitch {
    static func bundledRuntime(in app: URL) -> URL {
        app.appendingPathComponent("Contents/Resources/MFXSwitch")
    }

    private let id: String
    let support: URL
    let runtime: URL
    let directory: URL

    static let machineDirectory = URL(fileURLWithPath: "/Library/Application Support/MFXSwitch", isDirectory: true)

    static func registryTool(for app: String) -> URL {
        machineDirectory.appendingPathComponent(app == "OmniScale Local" ? ".omniscale-local-registry" : ".omniscale-registry")
    }

    static func protectedItem(_ url: URL, type: mode_t) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == type &&
            info.st_uid == 0 && info.st_mode & 0o022 == 0
    }

    var registryProtected: Bool {
        Self.protectedItem(directory, type: S_IFDIR) &&
            Self.protectedItem(directory.appendingPathComponent("providers"), type: S_IFDIR)
    }

    init(support: URL, runtime: URL, directory: URL = MFXSwitch.machineDirectory) {
        self.directory = directory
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
    var anrDirectory: URL { support.appendingPathComponent(ProviderChannels.root + "/ANR") }
    // ANRPlugin.swift maintains this link to the build it assembled from the import.
    var hasANR: Bool {
        fm.isReadableFile(atPath: support.appendingPathComponent(ProviderChannels.root +
            "/FrameGenerators/anr/Contents/Resources/runtime/manifest.json").path)
    }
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

    func registerOnInstall() throws {
        switch registration {
        case .blocked, .other: return
        case .missing, .ours, .previousCopy: try register()
        }
        // Creation is exclusive. Preserve even a dangling or concurrently created default.
        if current == .missing {
            do { try makeDefault() }
            catch { if current == .missing { throw error } }
        }
    }

    func installSharedWeights() throws {
        struct Weight: Decodable {
            let name: String
            let bytes: Int
            let sha256: String
            let fingerprint: String
        }
        let source = runtime.deletingLastPathComponent().appendingPathComponent("SharedWeights")
        let catalog = try Data(contentsOf: runtime.appendingPathComponent("Notices/fsr4_weights.json"))
        let models = try JSONDecoder().decode([String: [String: Weight]].self, from: catalog)
        let store = directory.appendingPathComponent("weights/sha256")
        let root = open(store.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(root) }
        for (model, files) in models {
            guard model.wholeMatch(of: /[A-Za-z0-9_-]+(?:[.][A-Za-z0-9_-]+)*/) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let dir = openat(root, model, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dir >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(dir) }
            for (filename, weight) in files {
                guard filename.wholeMatch(of: /[a-z]+-[a-z]+-[a-z]+-[0-9a-f]{16}-[0-9a-f]{64}/) != nil,
                      filename.hasSuffix("-" + weight.fingerprint + "-" + weight.sha256),
                      weight.name.wholeMatch(of: /[a-zA-Z0-9_-]+[.]bin/) != nil else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let input = source.appendingPathComponent(weight.name)
                let data = try Data(contentsOf: input)
                let marker = data.prefix(64).reduce(UInt64(0)) { ($0 &* 1_000_003) &+ UInt64($1) }
                guard String(format: "%016llx", marker) == weight.fingerprint,
                      data.count == weight.bytes,
                      SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == weight.sha256
                else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: input.path]) }
                try installWeight(data, filename: filename, root: root, dir: dir)
            }
        }
    }

    // Keep a matching file or symlink. Publish verified bytes from the sticky
    // staging parent and replace only the entry, never the target of a link.
    private func installWeight(_ data: Data, filename: String, root: Int32, dir: Int32) throws {
        let existing = openat(dir, filename, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY)
        if existing >= 0 {
            let file = FileHandle(fileDescriptor: existing, closeOnDealloc: true)
            defer { try? file.close() }
            var target = stat()
            if fstat(existing, &target) == 0, target.st_mode & S_IFMT == S_IFREG,
               target.st_size == data.count, try file.read(upToCount: data.count + 1) == data { return }
        }
        let temp = "." + UUID().uuidString
        let fd = openat(root, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = unlinkat(root, temp, 0) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try output.write(contentsOf: data)
        guard fchmod(fd, 0o644) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try output.close()
        guard renameat(root, temp, dir, filename) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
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

    // Inspect the native slice without running a candidate's dylib initializers.
    private static func isProviderLibrary(_ library: URL) -> Bool {
        var found = false
        let result = macho_best_slice(library.path) { header, _, size in
            guard header.pointee.filetype == MH_DYLIB, header.pointee.magic == MH_MAGIC_64 else { return }
            let bytes = UnsafeRawBufferPointer(start: header, count: size)
            var offset = MemoryLayout<mach_header_64>.size
            let end = offset + Int(header.pointee.sizeofcmds)
            guard end <= size else { return }
            for _ in 0..<header.pointee.ncmds {
                guard end - offset >= MemoryLayout<load_command>.size else { return }
                let command = bytes.loadUnaligned(fromByteOffset: offset, as: load_command.self)
                let length = Int(command.cmdsize)
                guard length >= MemoryLayout<load_command>.size, length <= end - offset else { return }
                let start, count: Int
                switch command.cmd {
                case LC_DYLD_EXPORTS_TRIE:
                    guard length >= MemoryLayout<linkedit_data_command>.size else { return }
                    let trie = bytes.loadUnaligned(fromByteOffset: offset, as: linkedit_data_command.self)
                    start = Int(trie.dataoff)
                    count = Int(trie.datasize)
                case UInt32(LC_DYLD_INFO), LC_DYLD_INFO_ONLY:
                    guard length >= MemoryLayout<dyld_info_command>.size else { return }
                    let info = bytes.loadUnaligned(fromByteOffset: offset, as: dyld_info_command.self)
                    start = Int(info.export_off)
                    count = Int(info.export_size)
                default:
                    offset += length
                    continue
                }
                guard count <= size - start else { return }
                found = exportsProviderEntry(UnsafeRawBufferPointer(rebasing: bytes[start..<(start + count)]))
                return
            }
        }
        return result == 0 && found
    }

    // Follow only the matching edges of dyld's export trie. Each edge must
    // consume part of the name, so malformed cycles cannot loop indefinitely.
    private static func exportsProviderEntry(_ trie: UnsafeRawBufferPointer) -> Bool {
        var name = "_mfxswitch_get_provider".utf8[...]
        var cursor = 0
        // The trie size and all offsets fit in 32 bits.
        func readULEB() -> Int? {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                guard cursor < trie.count else { return nil }
                let byte = trie[cursor]
                cursor += 1
                value |= Int(byte & 0x7f) << shift
                if byte < 0x80 { return value }
            }
            return nil
        }
        nodes: while let terminal = readULEB(), terminal <= trie.count - cursor {
            if name.isEmpty { return terminal > 0 }
            cursor += terminal
            guard cursor < trie.count else { return false }
            let children = trie[cursor]
            cursor += 1
            for _ in 0..<children {
                guard let end = trie[cursor...].firstIndex(of: 0), end > cursor else { return false }
                let edge = trie[cursor..<end]
                cursor = end + 1
                guard let next = readULEB() else { return false }
                if name.starts(with: edge) {
                    name = name.dropFirst(edge.count)
                    cursor = next
                    continue nodes
                }
            }
            return false
        }
        return false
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
            guard let library = Self.library(in: folder), Self.isProviderLibrary(library),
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
