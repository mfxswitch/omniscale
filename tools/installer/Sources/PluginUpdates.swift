// SPDX-License-Identifier: MIT
import CryptoKit
import Sparkle
import Foundation

// Sparkle parses appcasts, verifies signatures and extracts ZIPs. The provider's
// installer preserves the immutable bundle used by each running game.
struct PluginUpdate: Sendable {
    enum Failure: Error {
        case identity, incompatible, weights, changed
    }

    struct Build: Comparable, Sendable {
        let parts: [Int]

        init?(_ text: String?) {
            guard let text else { return nil }
            let fields = text.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...3).contains(fields.count) else { return nil }
            var parts = [0, 0, 0]
            for (i, field) in fields.enumerated() {
                guard field.count <= 9, field.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let value = Int(field) else { return nil }
                parts[i] = value
            }
            self.parts = parts
        }

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
    }

    static func https(_ value: String?) -> URL? {
        #if PLUGIN_UPDATE_TEST
        if let value, let url = URL(string: value), url.scheme == "http", url.host == "127.0.0.1" { return url }
        #endif
        guard let value, let url = URL(string: value, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        return url
    }

    let plugin: UpscalerPlugin
    let origin: PluginOrigin
    let feed: URL
    let key: Data
    let build: Build

    init?(_ plugin: UpscalerPlugin) {
        guard let feed = Self.https(plugin.feedURL), let origin = PluginOrigin(feed), origin.accepts(plugin.id),
              let raw = plugin.publicKey,
              let key = Data(base64Encoded: raw), key.count == 32,
              let build = Build(plugin.version) else { return nil }
        self.plugin = plugin
        self.origin = origin
        self.feed = feed
        self.key = key
        self.build = build
    }

    // Consent follows a publisher and feed, never a reused plugin ID alone.
    var preference: String {
        let fields = [plugin.id, plugin.modelID, feed.absoluteString, key.base64EncodedString(),
                      plugin.team ?? "", plugin.adHoc == true ? "adhoc" : "signed"]
        return SHA256.hash(data: Data(fields.joined(separator: "\0").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func validate(_ candidate: UpscalerPlugin, version: String) throws {
        guard let next = PluginUpdate(candidate), next.preference == preference,
              candidate.version == version, next.build > build,
              candidate.experimental != true || plugin.experimental == true else { throw Failure.identity }
        if candidate.issue == "weights" { throw Failure.weights }
        guard candidate.available else { throw Failure.incompatible }
    }

    func inspect(_ url: URL, tool: String) throws -> UpscalerPlugin {
        let result = runCommand(tool, ["inspect", url.path])
        guard result.ok, let item = try? JSONDecoder().decode(UpscalerPlugin.self, from: Data(result.output.utf8))
        else { throw Failure.identity }
        return item
    }
}

// Sparkle owns a disposable, per-account copy. Its applicationBundle must
// never be the manager, which would make installation wait for us to quit.
@MainActor
final class PluginUpdater: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    let update: PluginUpdate
    let directory: URL
    var bundle: URL { directory.appendingPathComponent("Plugin.mfxplugin") }
    var receipt: URL { directory.appendingPathComponent("origin-checked-pending") }
    private var updater: SPUUpdater?
    private var cancelDownload: (() -> Void)?
    private var remaining: UInt64 = 0
    private(set) var manual = false
    private var enabled = false
    private var approvedVersion: String?
    private var rejected = false
    private var installed = false
    private let limit: UInt64 = 256 * 1024 * 1024
    enum Event { case ready, checking, installed(String), current, failed, rejected }
    var notify: ((Event) -> Void)?

    init(_ update: PluginUpdate, root: URL) {
        self.update = update
        directory = root.appendingPathComponent(update.preference).appendingPathComponent(update.plugin.sha256)
    }

    func start(tool: String, check: Bool) async throws {
        manual = check
        let path = bundle, folder = directory, pending = receipt
        let recovered = try await Task.detached(priority: .utility) { [update] () -> String? in
            let fm = FileManager.default
            if let version = try? String(contentsOf: pending, encoding: .utf8),
               let item = try? update.inspect(path, tool: tool), item.version == version,
               item.sha256 != update.plugin.sha256 {
                return version
            }
            guard let source = update.plugin.path else { throw PluginUpdate.Failure.identity }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
            try fm.copyItem(at: URL(fileURLWithPath: source), to: path)
            let seed = try update.inspect(path, tool: tool)
            guard seed.sha256 == update.plugin.sha256, PluginUpdate(seed)?.preference == update.preference
            else { throw PluginUpdate.Failure.identity }
            try? fm.removeItem(at: pending)
            return nil
        }.value
        guard notify != nil else { return }
        if let recovered { notify?(.installed(recovered)); return }
        guard enabled || check else { notify?(.ready); return }
        guard let host = Bundle(url: path) else { throw PluginUpdate.Failure.identity }
        let driver = SPUUpdater(hostBundle: host, applicationBundle: host, userDriver: self, delegate: self)
        updater = driver
        // Use Sparkle's scheduled checks and user driver for both paths.
        // The separate silent download driver bypasses user-driver callbacks.
        driver.automaticallyChecksForUpdates = enabled
        driver.automaticallyDownloadsUpdates = false
        driver.updateCheckInterval = 86400
        try driver.start()
        if check { checkNow() } else { notify?(.ready) }
    }

    func setScheduling(_ automatic: Bool) {
        enabled = automatic
        updater?.automaticallyChecksForUpdates = automatic
    }

    func stop() {
        // A deliberate removal or opt-out supersedes crash recovery.
        try? FileManager.default.removeItem(at: receipt)
        notify = nil
        enabled = false
        updater?.automaticallyChecksForUpdates = false
        cancelDownload?()
        cancelDownload = nil
        updater = nil
    }

    func checkNow() {
        guard let updater, !updater.sessionInProgress else { return }
        manual = true
        updater.checkForUpdates()
    }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
    func feedURLString(for updater: SPUUpdater) -> String? { update.feed.absoluteString }
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: enabled, sendSystemProfile: false))
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard notify != nil, enabled || manual, item.channel == nil, !item.isDeltaUpdate,
              item.installationType == "application", let url = item.fileURL,
              update.origin.allowsArchive(url), url.pathExtension.lowercased() == "zip",
              item.contentLength > 0, item.contentLength <= limit,
              let build = PluginUpdate.Build(item.versionString), build > update.build,
              (try? item.versionString.write(to: receipt, atomically: true, encoding: .utf8)) != nil
        else { rejected = true; reply(.dismiss); return }
        approvedVersion = item.versionString
        remaining = item.contentLength
        notify?(.checking)
        reply(.install)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { notify?(.checking) }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { cancelDownload = cancellation }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        if length > remaining { cancelDownload?() }
    }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        if length > remaining { cancelDownload?() } else { remaining -= length }
    }
    func showDownloadDidStartExtractingUpdate() { cancelDownload = nil }
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { reply(.dismiss) }
    func showInstallingUpdate(withApplicationTerminated terminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}
    func dismissUpdateInstallation() {}
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        installed = true
        acknowledgement()
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor check: SPUUpdateCheck, error: Error?) {
        defer {
            manual = false
            approvedVersion = nil
            cancelDownload = nil
            rejected = false
            installed = false
        }
        if rejected {
            notify?(.rejected)
        } else if let error {
            let e = error as NSError
            notify?(e.domain == SUSparkleErrorDomain && e.code == 1001 ? .current : .failed)
        } else if let version = approvedVersion {
            // A completed cycle alone can also mean no update or a dismissal.
            notify?(installed ? .installed(version) : .failed)
        } else {
            notify?(.current)
        }
    }
}
