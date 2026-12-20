// SPDX-License-Identifier: MIT
import Foundation

// Compare publisher-controlled URLs before transport redirects. Signature and
// feed pinning are separate requirements, including when two URLs share a host.
enum PluginOrigin: Equatable, Sendable {
    case github(String, String)
    case domain(String)
    #if PLUGIN_UPDATE_TEST
    case fixture(Int?)
    #endif

    init?(_ url: URL) {
        guard PluginUpdate.https(url.absoluteString) != nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.percentEncodedHost?.lowercased() else { return nil }
        #if PLUGIN_UPDATE_TEST
        if host == "127.0.0.1", url.scheme == "http" { self = .fixture(url.port); return }
        #endif
        if host == "github.com" {
            let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard url.port == nil || url.port == 443, url.query == nil,
                  path.count == 7, path[0].isEmpty,
                  path[1].wholeMatch(of: /[A-Za-z0-9-]+/) != nil,
                  path[2].wholeMatch(of: /[A-Za-z0-9_.-]+/) != nil,
                  path[3] == "releases",
                  (path[4] == "latest" && path[5] == "download") || path[4] == "download",
                  path.dropFirst().allSatisfy({ segment in
                      guard let value = segment.removingPercentEncoding else { return false }
                      return !value.isEmpty && value != "." && value != ".." &&
                          !value.contains("/") && !value.contains("\\")
                  }) else { return nil }
            self = .github(path[1].lowercased(), path[2].lowercased())
        } else {
            guard let domain = Self.publisherDomain(host), domain != "github.com" else { return nil }
            self = .domain(domain)
        }
    }

    func allowsArchive(_ url: URL) -> Bool {
        guard PluginOrigin(url) == self else { return false }
        if case .github = self { return url.pathComponents[4] == "download" }
        return true
    }

    func accepts(_ id: String) -> Bool {
        let id = id.lowercased()
        let prefix: String
        switch self {
        case .github(let owner, let repo):
            prefix = "io.github.\(owner).\(repo)"
        case .domain(let domain):
            guard !id.hasPrefix("io.github.") && id != "io.github" else { return false }
            prefix = domain.split(separator: ".").reversed().joined(separator: ".")
        #if PLUGIN_UPDATE_TEST
        case .fixture: return id.hasPrefix("org.example.")
        #endif
        }
        return id == prefix || id.hasPrefix(prefix + ".")
    }

    // Include PRIVATE rules so unrelated tenants on shared hosts stay separate.
    private static let suffixes: Set<String> = {
        guard let file = Bundle.main.url(forResource: "public_suffix_list", withExtension: "dat"),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.hasPrefix("//") else { return nil }
            let rule = String(line)
            if rule.utf8.allSatisfy({ $0 < 128 }) { return rule }
            let prefix = rule.hasPrefix("!") ? "!" : rule.hasPrefix("*.") ? "*." : ""
            guard let ascii = URL(string: "https://" + rule.dropFirst(prefix.count))?.host else { return nil }
            return prefix + ascii
        })
    }()

    private static func publisherDomain(_ host: String) -> String? {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2,
              labels.last?.wholeMatch(of: /[a-z][a-z0-9-]+/) != nil,
              labels.allSatisfy({ $0.wholeMatch(of: /[a-z0-9-]{1,63}/) != nil &&
                  !$0.hasPrefix("-") && !$0.hasSuffix("-") }), !suffixes.isEmpty else { return nil }
        var suffix = ""
        var length = 1
        for (index, label) in labels.reversed().enumerated() {
            if index > 0 && suffixes.contains("*." + suffix) { length = index + 1 }
            suffix = index == 0 ? String(label) : label + "." + suffix
            if suffixes.contains("!" + suffix) { length = index; break }
            if suffixes.contains(suffix) { length = index + 1 }
        }
        guard labels.count > length else { return nil }
        return labels.suffix(length + 1).joined(separator: ".")
    }
}
