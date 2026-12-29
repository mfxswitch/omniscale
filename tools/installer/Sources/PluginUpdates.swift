// SPDX-License-Identifier: MIT
import CryptoKit
import Sparkle
import Foundation
import Observation

// Sparkle parses appcasts, verifies signatures and extracts ZIPs. The provider's
// installer preserves the immutable bundle used by each running game.
struct PluginUpdate: Sendable {
    /// What updates need to know about an installed plugin of either type.
    struct Plugin: Sendable {
        let id, sha256: String
        /// The model ID of an upscaler, or the plugin type.
        let role: String
        let pathExtension: String
        let version, path, feedURL, publicKey, team: String?
        let adHoc, experimental: Bool
        let issue: String?
    }

    /// Reads and validates a bundle without running its code.
    typealias Inspector = @Sendable (URL) throws -> Plugin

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

    let plugin: Plugin
    let origin: PluginOrigin
    let feed: URL
    let key: Data
    let build: Build

    init?(_ plugin: Plugin) {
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
        let fields = [plugin.id, plugin.role, feed.absoluteString, key.base64EncodedString(),
                      plugin.team ?? "", plugin.adHoc ? "adhoc" : "signed"]
        return SHA256.hash(data: Data(fields.joined(separator: "\0").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func validate(_ candidate: Plugin, version: String) throws {
        guard let next = PluginUpdate(candidate), next.preference == preference,
              candidate.version == version, next.build > build,
              !candidate.experimental || plugin.experimental else { throw Failure.identity }
        if candidate.issue == "weights" { throw Failure.weights }
        guard candidate.issue == nil else { throw Failure.incompatible }
    }
}

/// A manager that installs one type of plugin.
@MainActor
protocol PluginUpdateHost: AnyObject {
    var updatable: [PluginUpdate] { get }
    /// False while an import or another change is in progress.
    var acceptsUpdates: Bool { get }
    var updateInspector: PluginUpdate.Inspector { get }
    var updatedMessage: String { get }
    /// Replace the installed build with a validated one. Check `isCurrent` after waiting,
    /// and throw `PluginUpdate.Failure.changed` if the installed plugin is no longer the same.
    func activate(_ candidate: PluginUpdate.Plugin, at bundle: URL, for update: PluginUpdate,
                  isCurrent: () -> Bool) async throws
}

/// Checks the feeds of installed plugins. Upscalers and frame generators share the user's choices.
@MainActor @Observable
final class PluginUpdates {
    static let shared = PluginUpdates()

    private(set) var updating: Set<String> = []
    private(set) var status: [String: String] = [:]
    /// Publishers of plugins that ship with the app. Their updates follow the global setting.
    private var defaultPublishers: Set<String> = []
    private var subscriptions: [String: String]
    private let defaults: UserDefaults
    private let root: URL
    private struct Driver {
        let updater: PluginUpdater
        weak var host: (any PluginUpdateHost)?
    }
    private final class Host {
        weak var value: (any PluginUpdateHost)?
        init(_ value: any PluginUpdateHost) { self.value = value }
    }
    @ObservationIgnored private var hosts: [Host] = []
    @ObservationIgnored private var drivers: [String: Driver] = [:]
    private static let subscriptionsKey = "AutomaticPluginUpdates"
    private static let globalKey = "AutomaticPluginUpdatesEnabled"
    private(set) var automaticChoice: Bool?
    var enabled: Bool { automaticChoice ?? false }

    init(defaults: UserDefaults = .standard, root: URL? = nil) {
        self.defaults = defaults
        automaticChoice = defaults.object(forKey: Self.globalKey) as? Bool
        subscriptions = defaults.dictionary(forKey: Self.subscriptionsKey) as? [String: String] ?? [:]
        self.root = root ?? URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "OmniScale")
            .appendingPathComponent("PluginUpdates")
            .appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.globalKey)
        let changed = enabled != self.enabled
        automaticChoice = enabled
        guard changed else { return }
        for (id, driver) in drivers where optedIn(driver.updater.update) {
            if enabled || driver.updater.manual {
                driver.updater.setScheduling(enabled)
            } else {
                stop(id)
                status[id] = nil
            }
        }
        if enabled { for host in hosts { host.value.map(reconcile) } }
    }

    func automatic(_ update: PluginUpdate) -> Bool { enabled && optedIn(update) }

    func optedIn(_ update: PluginUpdate) -> Bool {
        if let choice = subscriptions[update.plugin.id] { return choice == update.preference }
        return defaultPublishers.contains(update.preference)
    }

    func setAutomatic(_ enabled: Bool, for update: PluginUpdate, in host: any PluginUpdateHost) {
        subscriptions[update.plugin.id] = enabled ? update.preference : "off"
        defaults.set(subscriptions, forKey: Self.subscriptionsKey)
        stop(update.plugin.id)
        if automatic(update) { start(update, in: host, check: true) }
    }

    func trust(_ bundled: [PluginUpdate]) {
        defaultPublishers.formUnion(bundled.map(\.preference))
    }

    /// Follow the plugins a host has installed now.
    func reconcile(_ host: any PluginUpdateHost) {
        hosts.removeAll { $0.value == nil }
        if !hosts.contains(where: { $0.value === host }) { hosts.append(Host(host)) }
        let updates = host.updatable
        for (id, driver) in drivers where driver.host == nil || driver.host === host && !updates.contains(where: {
            $0.plugin.sha256 == driver.updater.update.plugin.sha256 && $0.preference == driver.updater.update.preference
        }) { stop(id) }
        for update in updates where drivers[update.plugin.id] == nil {
            let receipt = PluginUpdater(update, root: root).receipt
            if automatic(update) || FileManager.default.fileExists(atPath: receipt.path) {
                start(update, in: host, check: false)
            }
        }
    }

    func check(_ update: PluginUpdate, in host: any PluginUpdateHost) {
        let id = update.plugin.id
        guard host.acceptsUpdates, !updating.contains(id) else { return }
        if let driver = drivers[id] { driver.updater.checkNow() }
        else { start(update, in: host, check: true) }
    }

    /// The user removed a plugin. Keep an explicit opt-out for a later reinstall.
    func forget(_ id: String) {
        stop(id)
        if subscriptions[id] != "off" {
            subscriptions.removeValue(forKey: id)
            defaults.set(subscriptions, forKey: Self.subscriptionsKey)
        }
        status[id] = nil
    }

    private func stop(_ id: String) {
        drivers.removeValue(forKey: id)?.updater.stop()
        updating.remove(id)
    }

    private func start(_ update: PluginUpdate, in host: any PluginUpdateHost, check: Bool) {
        let id = update.plugin.id
        let updater = PluginUpdater(update, root: root)
        updater.setScheduling(automatic(update))
        drivers[id] = Driver(updater: updater, host: host)
        updating.insert(id)
        updater.notify = { [weak self, weak updater] event in
            guard let self, let updater, self.drivers[id]?.updater === updater else { return }
            self.updating.remove(id)
            switch event {
            case .ready:
                if !self.automatic(update) { self.stop(id) }
            case .checking:
                self.updating.insert(id)
                self.status[id] = String(localized: "Checking for updates…")
            case .current: self.status[id] = String(localized: "Up to date")
            case .failed: self.status[id] = String(localized: "Couldn’t download the update or read the feed.")
            case .rejected: self.status[id] = String(localized: "Update verification failed. Current version kept.")
            case .installed(let version):
                self.updating.insert(id)
                self.activate(updater, version: version)
            }
        }
        let inspect = host.updateInspector
        Task {
            do {
                guard drivers[id]?.updater === updater else { return }
                try await updater.start(inspect: inspect, check: check)
            } catch {
                guard drivers[id]?.updater === updater else { return }
                updater.notify?(.rejected)
                stop(id)
            }
        }
    }

    private func activate(_ updater: PluginUpdater, version: String) {
        let update = updater.update, bundle = updater.bundle, id = update.plugin.id
        guard let host = drivers[id]?.host else { return stop(id) }
        let inspect = host.updateInspector
        Task {
            defer {
                if drivers[id]?.updater === updater {
                    stop(id)
                    if automatic(update) { start(update, in: host, check: false) }
                }
            }
            do {
                let candidate = try await Task.detached(priority: .utility) {
                    let candidate = try inspect(bundle)
                    try update.validate(candidate, version: version)
                    return candidate
                }.value
                try await host.activate(candidate, at: bundle, for: update) { drivers[id]?.updater === updater }
                try? FileManager.default.removeItem(at: updater.directory)
                status[id] = host.updatedMessage
            } catch PluginUpdate.Failure.weights {
                status[id] = String(localized: "Update requires additional weights. Current version kept.")
            } catch PluginUpdate.Failure.incompatible {
                status[id] = String(localized: "Update is incompatible with this Mac.")
            } catch PluginUpdate.Failure.changed {
                status[id] = String(localized: "Couldn’t install the update. Refresh and try again.")
            } catch PluginUpdate.Failure.identity {
                status[id] = String(localized: "Update verification failed. Current version kept.")
            } catch {
                status[id] = String(localized: "Couldn’t download the update or read the feed.")
            }
        }
    }
}

// Sparkle owns a disposable, per-account copy. Its applicationBundle must
// never be the manager, which would make installation wait for us to quit.
@MainActor
final class PluginUpdater: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    let update: PluginUpdate
    let directory: URL
    var bundle: URL { directory.appendingPathComponent("Plugin." + update.plugin.pathExtension) }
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

    func start(inspect: @escaping PluginUpdate.Inspector, check: Bool) async throws {
        manual = check
        let path = bundle, folder = directory, pending = receipt
        let recovered = try await Task.detached(priority: .utility) { [update] () -> String? in
            let fm = FileManager.default
            if let version = try? String(contentsOf: pending, encoding: .utf8),
               let item = try? inspect(path), item.version == version,
               item.sha256 != update.plugin.sha256 {
                return version
            }
            guard let source = update.plugin.path else { throw PluginUpdate.Failure.identity }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
            try fm.copyItem(at: URL(fileURLWithPath: source), to: path)
            let seed = try inspect(path)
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
