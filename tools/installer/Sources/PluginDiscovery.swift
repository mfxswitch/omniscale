// SPDX-License-Identifier: MIT
import CryptoKit
import Foundation

enum PluginSource: Equatable {
    case feed(URL)
    case repository(String)

    static let suffix = ".mfxplugin.xml"

    init(_ text: String) throws {
        guard let url = PluginUpdate.https(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw DiscoveryError.address
        }
        if url.pathExtension.lowercased() == "xml" {
            self = .feed(url)
            return
        }
        guard url.host?.lowercased() == "github.com", url.query == nil, url.port == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              parts.wholeMatch(of: #/\/[A-Za-z0-9-]+\/[A-Za-z0-9_.-]+\/?/#) != nil,
              ![".", ".."].contains(url.lastPathComponent), !parts.contains("/../"), !parts.contains("/./")
        else { throw DiscoveryError.address }
        self = .repository(parts.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let state: String
            let name: String
            let browser_download_url: URL
        }
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    static func feeds(_ data: Data, repo: String) throws -> [URL] {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease else { throw DiscoveryError.noReleases }
        let links = release.assets.compactMap { asset -> URL? in
            let link = asset.browser_download_url
            guard asset.state == "uploaded", asset.name.hasSuffix(suffix), asset.name.count > suffix.count,
                  PluginUpdate.https(link.absoluteString) != nil, link.host == "github.com",
                  link.path.lowercased().hasPrefix("/" + repo.lowercased() + "/releases/download/"),
                  link.lastPathComponent == asset.name else { return nil }
            return link
        }
        guard !links.isEmpty, links.count <= 128 else { throw DiscoveryError.noReleases }
        return links
    }

    func discover() async throws -> [PluginRelease] {
        switch self {
        case .feed(let url):
            return [try await PluginRelease.fetch(url)]
        case .repository(let repo):
            let api = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
            let data = try await PluginDownload.read(api, limit: 2 << 20)
            let links = try Self.feeds(data, repo: repo)
            var releases = [PluginRelease]()
            for link in links {
                try Task.checkCancellation()
                if let release = try? await PluginRelease.fetch(link) { releases.append(release) }
            }
            try Task.checkCancellation()
            guard !releases.isEmpty else { throw DiscoveryError.feed }
            return releases.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

enum DiscoveryError: LocalizedError {
    case address, origin, noReleases, feed, download, archive, signature, duplicate
    var errorDescription: String? {
        switch self {
        case .origin: String(localized: "The plugin ID, update feed and download must belong to the same GitHub repository or domain.")
        case .address: String(localized: "Enter an HTTPS URL for a GitHub repository or a .mfxplugin.xml file.")
        case .noReleases: String(localized: "No plugin feeds found in the latest stable release.")
        case .feed: String(localized: "No compatible signed plugin release found in the feed.")
        case .download: String(localized: "Couldn’t download the plugin or feed. Check the URL and try again.")
        case .archive: String(localized: "The archive must contain one valid signed plugin matching the release.")
        case .signature: String(localized: "The plugin archive signature or size is invalid.")
        case .duplicate: String(localized: "Choose only one plugin per plugin ID and model.")
        }
    }
}

// Serial delegate callbacks bound the actual bytes even for chunked responses.
// Use a fresh session without cookies, credentials or cached feed responses.
private final class PluginDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private var data = Data()
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    private init(limit: Int, continuation: AsyncThrowingStream<Data, Error>.Continuation) {
        self.limit = limit
        self.continuation = continuation
    }

    static func read(_ url: URL, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let receiver = PluginDownload(limit: limit, continuation: continuation)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config, delegate: receiver, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: url).resume()
        for try await response in stream { return response }
        throw CancellationError()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(PluginUpdate.https(request.url?.absoluteString) == nil ? nil : request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let valid = (response as? HTTPURLResponse)?.statusCode == 200 && response.expectedContentLength <= limit
        completionHandler(valid ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= limit - data.count else { dataTask.cancel(); return }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil || data.isEmpty {
            continuation.finish(throwing: DiscoveryError.download)
        } else {
            continuation.yield(data)
            continuation.finish()
        }
    }
}

struct PluginRelease: Identifiable, Sendable {
    let id: URL
    let name: String
    let version: String
    let archive: URL
    let size: Int
    let signature: Data

    static func fetch(_ url: URL) async throws -> Self {
        let data = try await PluginDownload.read(url, limit: 1 << 20)
        return try parse(data, from: url)
    }

    static func parse(_ data: Data, from url: URL) throws -> Self {
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE"), !xml.utf8.contains(0),
              let doc = try? XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever),
              let rss = doc.rootElement(), rss.name == "rss",
              let channel = rss.elements(forName: "channel").first else { throw DiscoveryError.feed }
        let namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        var best: (PluginUpdate.Build, Self)?
        for item in channel.elements(forName: "item") {
            func field(_ key: String) -> String? {
                item.elements(forLocalName: key, uri: namespace).first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard field("channel") == nil, field("tags") == nil, field("maximumSystemVersion") == nil,
                  let enclosure = item.elements(forName: "enclosure").first else { continue }
            func attribute(_ key: String) -> String? {
                enclosure.attribute(forLocalName: key, uri: namespace)?.stringValue
            }
            guard let version = field("version") ?? attribute("version"), let build = PluginUpdate.Build(version),
                  let archive = PluginUpdate.https(enclosure.attribute(forName: "url")?.stringValue),
                  archive.pathExtension.lowercased() == "zip", attribute("deltaFrom") == nil,
                  (attribute("installationType") ?? "application") == "application",
                  (attribute("os") ?? "macos") == "macos",
                  let size = Int(enclosure.attribute(forName: "length")?.stringValue ?? ""),
                  (1...256 * 1024 * 1024).contains(size),
                  let signature = Data(base64Encoded: attribute("edSignature") ?? ""), signature.count == 64
            else { continue }
            if let minimum = field("minimumSystemVersion") {
                guard let required = PluginUpdate.Build(minimum) else { continue }
                let p = required.parts
                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: p[0], minorVersion: p[1], patchVersion: p[2])) else { continue }
            }
            if let best, best.0 >= build { continue }
            let title = channel.elements(forName: "title").first?.stringValue ?? url.deletingPathExtension().lastPathComponent
            best = (build, Self(id: url, name: String(title.prefix(120)), version: version, archive: archive, size: size, signature: signature))
        }
        guard let best else { throw DiscoveryError.feed }
        return best.1
    }

    // GitHub lists the tag-specific asset. The plugin pins its stable alias.
    func matchesFeed(_ feed: URL) -> Bool {
        if feed == id { return true }
        guard id.host == "github.com", feed.host == id.host,
              id.port == nil, feed.port == nil, feed.query == nil else { return false }
        let components = id.pathComponents
        guard components.count >= 7, components[3] == "releases", components[4] == "download" else { return false }
        return feed.pathComponents == ["/", components[1], components[2], "releases", "latest", "download", id.lastPathComponent]
    }

    func prepare(tool: String, installed: [UpscalerPlugin]) async throws -> ReviewedPlugin {
        guard let origin = PluginOrigin(id), origin.allowsArchive(archive) else { throw DiscoveryError.origin }
        let bytes = try await PluginDownload.read(archive, limit: size)
        guard bytes.count == size else { throw DiscoveryError.signature }
        return try stage(bytes, tool: tool, installed: installed)
    }

    func stage(_ bytes: Data, tool: String, installed: [UpscalerPlugin]) throws -> ReviewedPlugin {
        func verify(_ key: Data) throws {
            guard bytes.count == size, let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
                  publicKey.isValidSignature(signature, for: bytes) else { throw DiscoveryError.signature }
        }
        let pinned = installed.compactMap(PluginUpdate.init).first { matchesFeed($0.feed) }
        if let pinned { try verify(pinned.key) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let zip = folder.appendingPathComponent("plugin.zip")
            let output = folder.appendingPathComponent("unpacked")
            try bytes.write(to: zip)
            let result = runCommand(tool, ["unpack", zip.path, output.path])
            guard result.ok, let plugin = try? JSONDecoder().decode(UpscalerPlugin.self, from: Data(result.output.utf8)),
                  plugin.version == version,
                  let paths = try? FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil),
                  paths.count == 1 else { throw DiscoveryError.archive }
            guard let update = PluginUpdate(plugin), PluginOrigin(id) == update.origin,
                  update.origin.allowsArchive(archive) else { throw DiscoveryError.origin }
            if let pinned, pinned.preference != update.preference { throw DiscoveryError.signature }
            try verify(update.key)
            try FileManager.default.removeItem(at: zip)
            return ReviewedPlugin(plugin: plugin, origin: id, source: paths[0], folder: folder,
                                  verifiedArchiveKey: update.key)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

final class ReviewedPlugin: Sendable, Identifiable {
    let plugin: UpscalerPlugin
    let origin: URL
    let source: URL
    private let folder: URL
    var id: String { plugin.id }
    let signer: String
    fileprivate init(plugin: UpscalerPlugin, origin: URL, source: URL, folder: URL, verifiedArchiveKey: Data) {
        // Only a verified archive signature proves control of the FSR 4 Sparkle key.
        let fsr4 = verifiedArchiveKey.base64EncodedString() == "sge5SE8Li89M234M0m0fx3gFY4X1JAoTuvWXjTPk1uE="
        signer = fsr4 ? String(localized: "Verified publisher") : plugin.signer
        self.plugin = plugin
        self.origin = origin
        self.source = source
        self.folder = folder
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
}
