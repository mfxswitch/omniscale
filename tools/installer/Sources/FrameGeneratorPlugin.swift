import Foundation
import CryptoKit
import Security

/// Local per-user engine plugins. Inspect the manifest and signature without
/// loading executable code in the manager. The approved bundle hash is the selector.
struct FrameGeneratorPlugin: Identifiable, Sendable {
    struct Manifest: Decodable, Sendable {
        let type, id, name, version: String
        let schemaVersion, abi, multiplier: Int
        let experimental: Bool?
        /// ANR keeps its release name, FG-V.B20.
        var displayVersion: String { version.first?.isNumber == true ? "v" + version : version }
    }
    /// Optional Sparkle settings from Contents/Info.plist.
    struct Feed: Sendable {
        let build, url, publicKey: String
        let team: String?
        let adHoc: Bool
    }
    let id: String
    let manifest: Manifest
    let url: URL
    let feed: Feed?
    var selector: String { "plugin:" + id }
    static var store: URL { Payload.installRoot.appendingPathComponent("FrameGenerators") }
    /// Upscaler plugins use .mfxplugin.
    static let pathExtension = "mfxframegen"
    static let binary = "Contents/MacOS/Generator"
    static let info = "Contents/Info.plist"
    static let metadata = "Contents/Resources/manifest.json"
    /// OmniScale assembles this one from the user's ANR import. See ANRPlugin.
    var isANR: Bool { manifest.id == ANRPlugin.identifier }

    /// SHA-256 over "<relative path>\0<SHA-256 of contents>\n" for every file,
    /// in byte order. bundle_digest in FrameGeneratorPlugin.h must match.
    private static func files(in bundle: URL) throws -> [(path: String, hash: String)] {
        let root = bundle.resolvingSymlinksInPath()
        guard let paths = FileManager.default.enumerator(atPath: root.path) else { throw CocoaError(.fileReadCorruptFile) }
        var result: [(path: String, hash: String)] = []
        var total = 0
        for case let path as String in paths where (path as NSString).lastPathComponent != ".DS_Store" {
            let item = root.appendingPathComponent(path)
            let info = try FileManager.default.attributesOfItem(atPath: item.path)
            if info[.type] as? FileAttributeType == .typeDirectory { continue }
            total += info[.size] as? Int ?? 0
            guard info[.type] as? FileAttributeType == .typeRegular, result.count < 4096, total <= 256 * 1024 * 1024
            else { throw CocoaError(.fileReadCorruptFile) }
            try autoreleasepool {
                result.append((path, hex(SHA256.hash(data: try Data(contentsOf: item, options: .mappedIfSafe)))))
            }
        }
        return result.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func inspect(_ url: URL) throws -> Self {
        let invalid = CocoaError(.fileReadCorruptFile)
        func file(_ path: String, limit: Int) throws -> URL {
            let item = url.appendingPathComponent(path)
            let info = try item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, let size = info.fileSize, (1...limit).contains(size),
                  item.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().appendingPathComponent(path).path
            else { throw invalid }
            return item
        }
        let json = try Data(contentsOf: file(metadata, limit: 65536))
        let manifest = try JSONDecoder().decode(Manifest.self, from: json)
        guard manifest.type == "frame-generator", manifest.schemaVersion == 1, manifest.abi == 1,
              manifest.multiplier == 2, !manifest.id.isEmpty, !manifest.version.isEmpty,
              (1...80).contains(manifest.name.count), manifest.name.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw invalid }
        let executable = try file(binary, limit: 256 * 1024 * 1024)
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        else { throw invalid }
        let listing = try files(in: url).map { $0.path + "\0" + $0.hash + "\n" }.joined()
        let info = (try? file(info, limit: 65536)).flatMap { try? Data(contentsOf: $0) }
        return Self(id: hex(SHA256.hash(data: Data(listing.utf8))), manifest: manifest, url: url,
                    feed: info.flatMap { feed($0, id: manifest.id, code: code) })
    }

    /// Require the same settings as upscaler plugins. Without them the plugin works but does not update.
    private static func feed(_ data: Data, id: String, code: SecStaticCode) -> Feed? {
        guard let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == id, let build = info["CFBundleVersion"] as? String,
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              info["SUAllowsKeyRotationBeforeExtraction"] as? Bool == false,
              info["SUAllowsPackageUpdates"] as? Bool == false,
              let url = info["SUFeedURL"] as? String, let key = info["SUPublicEDKey"] as? String else { return nil }
        var details: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess,
              let signing = details as? [String: Any], let flags = signing[kSecCodeInfoFlags as String] as? UInt32
        else { return nil }
        return Feed(build: build, url: url, publicKey: key, team: signing[kSecCodeInfoTeamIdentifier as String] as? String,
                    adHoc: SecCodeSignatureFlags(rawValue: flags).contains(.adhoc))
    }

    /// Check a bundle the user chose. Installed copies are named by digest only.
    static func open(_ url: URL) throws -> Self {
        guard url.pathExtension == pathExtension else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try inspect(url)
    }

    static func inventory(in root: URL = store) -> [Self] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url -> Self? in
            guard url.lastPathComponent.count == 64, let item = try? inspect(url),
                  item.id == url.lastPathComponent else { return nil }
            return item
        }.sorted { $0.manifest.name < $1.manifest.name }
    }

    func install(in root: URL = store) throws {
        let fm = FileManager.default
        let dest = root.appendingPathComponent(id)
        if (try? Self.inspect(dest).id) == id { return }
        let temp = root.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let source = url.resolvingSymlinksInPath()
        for (path, _) in try Self.files(in: url) {
            let target = temp.appendingPathComponent(path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source.appendingPathComponent(path), to: target)
        }
        // The user approved this hash. A source that changed since cannot install.
        guard try Self.inspect(temp).id == id else { throw CocoaError(.fileReadCorruptFile) }
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) } // damaged copy
        try fm.moveItem(at: temp, to: dest)
    }
}
